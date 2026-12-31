# Track

原生 iOS 客户端: 通过 Home Assistant 控制小爱 Pro。桌面小组件 (WidgetKit) + 灵动岛/锁屏实时活动 (ActivityKit), 按钮走 AppIntent。

- 首次打开在设置里填 HA 地址 + 长期令牌 (只存本机), 实体默认 media_player.ke_ting_xiaomi_zhi_neng_yin_xiang_pro_music
- 云编: .github/workflows/build-track.yml 出无签名 IPA, sibootx 签名安装 (占 2 个 App ID)
- 桌面刷新: timeline 按歌曲结束申请刷新; 设置→开发者→WidgetKit Developer Mode 打开后开发签名 App 不受刷新预算限制 (待实测)
- 灵动岛自然换歌更新: 无付费账号无 APNs 推送, 靠 App 前台轮询/按钮触发更新, 进度条自走
