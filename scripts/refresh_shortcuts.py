"""Generate two device-neutral SI Cellular workflows. Sign the output using macOS Shortcuts."""
import argparse
from pathlib import Path
import plistlib
import uuid

APP = "com.htx996.sideinstaller.cellular"
SYS = "is.workflow.actions."


def workflow(mode, bundle=APP):
    assert mode in ("wifi", "cellular")
    actions, questions = [], []

    def uid(key):
        return str(uuid.uuid5(uuid.NAMESPACE_URL, bundle + "/" + mode + "/" + key)).upper()

    def add(name, **kwargs):
        key = uid(str(len(actions)))
        params = dict(UUID=key, **kwargs)
        actions.append(dict(WFWorkflowActionIdentifier=name, WFWorkflowActionParameters=params))
        return key

    def app(intent, label, **kwargs):
        # The installed, re-signed app and VPN profile are user-specific.
        descriptor = dict(TeamIdentifier="0000000000", Name="SI Cellular",
                          BundleIdentifier=bundle, AppIntentIdentifier=intent)
        key = add(bundle + "." + intent, AppIntentDescriptor=descriptor, **kwargs)
        return dict(Type="ActionOutput", OutputUUID=key, OutputName=label)

    def token(source):
        return dict(WFSerializationType="WFTextTokenString",
                    Value=dict(string="\ufffc", attachmentsByRange={"{0, 1}": source}))

    def vpn(operation):
        prompt = "请选择要连接的 LocalDevVPN" if operation == "Connect" else "请选择同一个 LocalDevVPN，续签结束后断开"
        questions.append(dict(Category="Parameter", ActionIndex=len(actions), Text=prompt,
                              ParameterKey="WFVPN"))
        add(SYS + "vpn.set", WFVPNOperation=operation)

    def start(source, **params):
        group = uid("if/" + source["OutputUUID"])
        variable = dict(WFSerializationType="WFTextTokenAttachment", Value=source)
        add(SYS + "conditional", WFControlFlowMode=0, GroupingIdentifier=group,
            WFCondition=4, WFInput=dict(Type="Variable", Variable=variable), **params)
        return group

    def end(group):
        add(SYS + "conditional", WFControlFlowMode=2, GroupingIdentifier=group)

    network = app("RefreshNetworkIntent", "Get Refresh Network")
    branch = start(network, WFConditionalActionString=mode)
    vpn("Connect")
    add(SYS + "delay", WFDelayTime=2)
    if mode == "cellular":
        ready = app("NeedsCellularRefreshIntent", "Needs Cellular Refresh")
        check = start(ready, WFBooleanValue=True)
        # Nothing (not even error handling) may separate Prepare from recovery.
        add(SYS + "cellulardata.set", OnValue=False)
        result = app("PrepareCellularRefreshIntent", "Prepare Cellular Refresh")
        add(SYS + "cellulardata.set", OnValue=True)
        app("FinishCellularRefreshIntent", "Finish Cellular Refresh", preparation=token(result))
        end(check)
        vpn("Disconnect")
    else:
        summary = app("WiFiRefreshIntent", "Wi-Fi Auto Refresh")
        vpn("Disconnect")
        add(SYS + "notification", WFNotificationActionTitle="Wi-Fi 自动续签",
            WFNotificationActionSound=False, WFNotificationActionBody=token(summary))
    end(branch)
    add(SYS + "nothing")
    color = 463140863 if mode == "wifi" else 946986751
    return dict(WFWorkflowActions=actions, WFWorkflowImportQuestions=questions,
                WFWorkflowIcon=dict(WFWorkflowIconStartColor=color, WFWorkflowIconGlyphNumber=59511),
                WFWorkflowClientVersion="3036.0.4", WFWorkflowMinimumClientVersion=900,
                WFWorkflowMinimumClientVersionString="900", WFWorkflowHasOutputFallback=False,
                WFWorkflowInputContentItemClasses=[], WFQuickActionSurfaces=[], WFWorkflowTypes=[])


def verify(obj, mode, bundle):
    actions = obj["WFWorkflowActions"]
    params = [i["WFWorkflowActionParameters"] for i in actions]
    names = [i["WFWorkflowActionIdentifier"] for i in actions]
    keys = [p["UUID"] for p in params]
    assert len(set(keys)) == len(actions)
    assert names[0] == bundle + ".RefreshNetworkIntent"
    assert params[1]["WFConditionalActionString"] == mode
    assert params[1]["WFInput"]["Variable"]["Value"]["OutputUUID"] == keys[0]
    vpn = [k for k, n in enumerate(names) if n == SYS + "vpn.set"]
    assert [params[k]["WFVPNOperation"] for k in vpn] == ["Connect", "Disconnect"]
    assert [q["ActionIndex"] for q in obj["WFWorkflowImportQuestions"]] == vpn
    assert names[-1] == SYS + "nothing"
    assert not any(n in (SYS + "alert", SYS + "showresult", SYS + "airplanemode.set") for n in names)
    radios = [k for k, n in enumerate(names) if n == SYS + "cellulardata.set"]
    if mode == "wifi":
        assert not radios and names[4] == bundle + ".WiFiRefreshIntent"
        assert vpn == [2, 5]
        assert params[6]["WFNotificationActionBody"]["Value"]["attachmentsByRange"]["{0, 1}"]["OutputUUID"] == keys[4]
    else:
        assert names[4] == bundle + ".NeedsCellularRefreshIntent"
        assert params[5]["WFInput"]["Variable"]["Value"]["OutputUUID"] == keys[4]
        assert radios == [6, 8] and [params[k]["OnValue"] for k in radios] == [False, True]
        assert names[7] == bundle + ".PrepareCellularRefreshIntent"
        assert names[9] == bundle + ".FinishCellularRefreshIntent"
        assert params[9]["preparation"]["Value"]["attachmentsByRange"]["{0, 1}"]["OutputUUID"] == keys[7]
        assert vpn == [2, 11]
    groups = []
    for name, p in zip(names, params):
        if name == SYS + "conditional":
            if p["WFControlFlowMode"] == 0:
                groups.append(p["GroupingIdentifier"])
            else:
                assert p["WFControlFlowMode"] == 2 and groups.pop() == p["GroupingIdentifier"]
        if name.startswith(bundle + "."):
            assert name == bundle + "." + p["AppIntentDescriptor"]["AppIntentIdentifier"]
            assert groups or name.endswith(".RefreshNetworkIntent")
    assert not groups


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("directory", type=Path)
    parser.add_argument("--bundle", default=APP, help="Installed SI Cellular bundle ID")
    args = parser.parse_args()
    args.directory.mkdir(parents=True, exist_ok=True)
    for kind, filename in (("wifi", "Wi-Fi 自动续签"), ("cellular", "蜂窝自动续签")):
        dest = args.directory / (filename + ".shortcut")
        dest.write_bytes(plistlib.dumps(workflow(kind, args.bundle), fmt=plistlib.FMT_BINARY))
        verify(plistlib.loads(dest.read_bytes()), kind, args.bundle)
        print("Verified", dest)
