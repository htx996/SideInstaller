# 蜂窝网络自动续签实验版

基于 [SideInstaller by FrizzleM & Cyberfilo](https://github.com/FrizzleM/SideInstaller) 的 v2.7.5，见 [原许可](LICENSE.md)。这次修改为 [#296](https://github.com/FrizzleM/SideInstaller/issues/296) 新增三个快捷指令操作、设置开关、单次连接校验和测试。参考 [SideStore 的蜂窝数据切换思路](https://github.com/SideStore/SideStore/blob/develop/SideStore/Core/Shortcuts/CellularRefreshManager.swift)，使用 SideInstaller 自带的设备连接和签名流程。未引入 Minimuxer。

## Wi-Fi 与蜂窝自动续签（通用版）

1. 用上一版 SI Cellular 相同的签名账号、团队和应用标识覆盖更新，保留原配对和登录状态。首次安装请先打开应用，完成配对、登录、授权，在 Wi-Fi 下手动成功续签一次。SI Cellular 和官方版的数据独立。
2. 连接并测试 LocalDevVPN。在 SI Cellular 设置中打开「允许快捷指令通过蜂窝网络续签」。蜂窝流程仅支持 LocalDevVPN。
3. 导入「Wi-Fi 自动续签」和「蜂窝自动续签」，在每条的连接和断开操作中都选同一个 LocalDevVPN。通用文件没有绑定个人 VPN、团队或账号。如果重签工具改了包标识，出现未知操作时，请按下表从 SI Cellular 重新添加对应操作，并重新选择输出变量。不要同时运行旧的自动化。
4. 在解锁状态下分别试跑，首次运行请允许必要的权限。「运行时显示」可以保持开启，不必添加「显示结果」或「显示提醒」。在活动日志核对续签数量，在「我的应用」核对到期日。
5. 打开「快捷指令 → 自动化 → + → 特定时间」，选择每天及「立即运行」，选择对应快捷指令。两条错开时间，例如 Wi-Fi 09:00、蜂窝 09:15。两次运行独立判断当时网络，如果中间切换了网络，可能两次均执行或均跳过。仅需一种网络时只启用对应自动化。

| 快捷指令 | 操作顺序 |
| --- | --- |
| Wi-Fi 自动续签 | Get Refresh Network → 如果结果等于 `wifi` → 连接 LocalDevVPN → 等待 2 秒 → Wi-Fi Auto Refresh → 断开 LocalDevVPN → 结束如果 → 无操作 |
| 蜂窝自动续签 | Get Refresh Network → 如果结果等于 `cellular` → 连接 LocalDevVPN → 等待 2 秒 → Needs Cellular Refresh → 如果为真 → 关闭蜂窝数据 → Prepare Cellular Refresh → 打开蜂窝数据 → Finish Cellular Refresh → 结束内层如果 → 断开 LocalDevVPN → 结束外层如果 → 无操作 |

Finish 的 Preparation Result 请选择 Prepare 的输出变量，App 留空续签全部符合条件的应用。网络不可用、连接状态不明或网络不匹配时，模板跳过 VPN 和续签。两条都会在正常结束时断开所选 VPN，即使它原本已连接。若系统报错或中止，检查蜂窝数据及 VPN 是否恢复。两条都不修改 Wi-Fi 开关。

官方 v2.7.5 的「我的应用 → 用快捷指令每天续签」使用 Refresh All Apps 配合个人自动化。原有 Refresh All Apps 和 Refresh App 保留结果对话框。本版的 Wi-Fi Auto Refresh 返回续签计数，Finish Cellular Refresh 返回文字，正常结束均无需确认。Apple 要求登录或选择团队时仍需本人操作。

### 生成通用文件

在 Mac 的项目根目录运行以下命令。仅当安装时改了包标识，才需要在 Python 命令末尾加 `--bundle 真实的包标识`。签名时 Apple 会收到通用模板进行验证。不要在模板中放入配对文件、账号或验证码。

```sh
python3 scripts/refresh_shortcuts.py build/templates
mkdir -p build/signed
for item in build/templates/*.shortcut; do
  /usr/bin/shortcuts sign --mode anyone --input "$item" --output "build/signed/$(basename "$item")"
done
```

**务必把恢复蜂窝数据放在准备操作之后、判断结果之前。** 准备失败也会返回文本，便于下一步恢复网络。如果 iOS 终止了快捷指令、操作被取消或 App 被系统关闭，后续操作可能无法运行，请手动恢复网络。不要在通话、导航或依赖持续网络连接时测试。

如果仅关闭数据时本机配对服务仍不可用，可在解锁且不需要通话时，单独测试把上述两个蜂窝数据操作换成「飞行模式 → 打开」和「飞行模式 → 关闭」，Wi-Fi 保持断开。飞行模式会中断电话与移动网络。应用不会自行切换飞行模式。请勿叠加这两套开关。

## 续签结果

- **Finish Cellular Refresh** 仍返回文本，成功后不再请求显示「完成」对话框。可以保留旧动作的参数。若快捷指令中另有「显示结果」「显示提醒」或「快速查看」，这些操作仍会显示界面。
- 需要通知时，在 SI Cellular 的设置中打开「Wi-Fi 和蜂窝续签结果通知」，允许 iOS 通知。权限只在设置中申请。通知只显示成功数和总数或失败提示，详情请看活动日志。关闭通知不影响续签。
- 全部失败仍会向快捷指令报告错误。Apple 登录或权限确认依旧需要本人操作。若快捷指令连第一步都没有执行，SI Cellular 尚未被调用，无法发送结果通知。
- Wi-Fi Auto Refresh 和 Finish Cellular Refresh 都由 SI Cellular 发送本地通知。原有通知开关状态会保留。升级后请移除旧快捷指令中的「显示通知」以免重复提醒。网络不匹配时模板跳过续签，不会发送结果通知。

## 异常与验收

- 未授权、无配对记录、未连接 LocalDevVPN 或正忙时，应在关闭蜂窝数据之前终止。先看活动日志。
- 蜂窝续签成功后，Finish 会先完成应用列表回读再返回。把断开 LocalDevVPN 的动作排在 Finish 之后即可。若签名已成功但回读失败，活动日志会单独记录，请重新加载应用列表核对到期日。
- 若应用列表正在读取，准备阶段会给它最多 4 秒时间完成，两个检查点共用同一截止时间。Finish 恢复网络后也会为读取最多等 4 秒。安装、续签、导入配对文件及 App 内蜂窝操作不会被强行取消。活动日志记录了阻塞阶段与原因。
- 如果上次 Prepare 成功后快捷指令中断，先恢复网络。上次结果在准备成功 45 秒后过期，中途重试不会延长期限。若 Finish 已开始实际续签，请等待任务完成。请勿并行运行两条续签快捷指令。
- 准备阶段最多等 6 秒确认 Wi-Fi 已断开且 LocalDevVPN 可用。若蜂窝接口仍有地址，等 2 秒再验证实际设备连接，连接上限为 12 秒。Prepare 失败会返回固定原因码，恢复网络后由 Finish 显示原因。旧包的 failed 仍按失败处理。
- 关闭飞行模式或打开蜂窝数据后，紧接着运行 Finish（准备结果有效期 45 秒）。Finish 最多等 25 秒恢复网络。结果只能使用一次。进程重启、同一结果被重复调用、隧道失效或被其他任务替换，都需要重新执行完整流程。
- 恢复连接后最多等待约 10 秒检查网络路径。Apple 要求双重认证或团队选择时仍需本人处理。多个 App 可能超过系统后台时限。完整重装自身时 iOS 可能结束进程，请复核到期时间。
- 回归测试应覆盖常规 Wi-Fi、手动蜂窝流程、单个应用、全部应用、自身续签、断开 VPN、超时、锁屏和关闭开关。未经过真机验证，请保留原有可用签名方式。

## 登录排队修复测试版

已合入官方 2.7.5 正式发布的登录修复（#297），同时保留蜂窝续签操作和登录阶段提示。未登录时打开「证书」不发起登录。需要证书列表时，点「加载证书」。如果手动加载证书已在进行，安装会等它结束。证书请求失败且有安装在排队时，证书页不再轮询其他服务。不会并行发送验证码。

更新时沿用原 SI Cellular 的签名账户及应用标识，不删除官方版或清理登录记录。请先在 Wi-Fi 下直接从安装页操作，保持前台。登录步骤会显示当前网络阶段。若失败，请记录构建号、提示和脱敏错误行。不要分享密码、验证码、配对文件或完整账户信息。若仍收到 -20970，请停止重试。真机登录及蜂窝续签需要分别验证。
