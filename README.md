# 玄戒 O1 调度调整

基于 sysfs 的玄戒 O1（小米 15S Pro / dijun）调度模块，通过 KernelSU / SukiSU 加载。

## 设计原则

- **不做轮询**：场景切换、锁屏/解锁全部依赖系统事件（Joyose 游戏事件、`screen_toggled`、`wm_set_resumed_activity`）
- **可回滚**：所有写入节点在开机时备份，切档自动还原；`restore` 可一键回到官方值
- **不碰内核调频参数**：不改 hispeed / target_loads / PELT，只调整上限与任务放置

## 功能

| 模块 | 说明 |
|---|---|
| 三档调度 | 自动（跟随游戏事件）/ 日常 / 游戏 |
| CPU | 日常：P4 上限 2544MHz、X925 单核；游戏：P4 3043MHz、X925 双核 |
| GPU | 游戏档可锁恒定频率（min=max）；温控上限 1392MHz；降频阈值 85/90℃ |
| 内存 | 游戏档可锁 8533 / 9600MHz |
| 任务分区 | cpuset + uclamp，后台压小核、前台限制 P4、X925 留给顶层应用 |
| xres boost | 日常下压抬频下限，游戏保持官方 |
| 锁屏低功耗 | 锁屏时 X925 下线、boost 压低；解锁事件立即恢复 |
| 温度伪装 | 仅游戏档：游戏读到 真实−X℃，监控软件仍读真实值 |
| 温控覆盖 | 日常 conservative / 游戏 aggressive（需 NoMount） |

## 使用

刷入模块后重启，在 KernelSU / SukiSU 管理器打开 WebUI 切换档位。

命令行：

```sh
su -c "sh /data/adb/modules/xring-calib/scripts/ctl.sh status"
su -c "sh /data/adb/modules/xring-calib/scripts/ctl.sh set game"
su -c "sh /data/adb/modules/xring-calib/scripts/ctl.sh restore"
```

## 配置

所有可调项在 `config.conf`，改完执行 `ctl.sh set <档位>` 或重启生效。

## 注意

- 温度伪装只在游戏档生效；系统温控同样会读到伪装值，高温下不会及时降频，请自行评估散热
- 温控 XML 覆盖依赖 NoMount，未安装时自动跳过，sysfs 阈值仍生效

## 许可

仅供个人学习研究使用，刷机有风险，自负后果。
