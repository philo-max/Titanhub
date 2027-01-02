# Titanhub · 许可及第三方来源清单

Titanhub 项目原创、由项目贡献者有权许可的代码沿用仓库此前声明的
[MIT](../LICENSE)。该许可不覆盖第三方规则、图像、媒体、适配代码或依赖中
由其他权利人拥有的部分。第三方项目的独立许可不因本仓库 README 而改变。

| 范围 | 已确认来源 | 许可/处理 |
|---|---|---|
| `apps/mobile/assets/kazumi/`、`server/src/plugins/rules/` | [Predidit/KazumiRules](https://github.com/Predidit/KazumiRules) | 上游当前声明 MIT；[原始声明](licenses/KazumiRules-MIT.txt)须随再分发保留。逐条规则的原始作者及快照提交仍应补录。 |
| `apps/mobile/assets/venera/` | [venera-app/venera-configs](https://github.com/venera-app/venera-configs) | 截至 2027-01-01，上游仓库 API 未返回 LICENSE；不能假设允许重新分发或商业使用。明确获得授权、逐条确认许可或从发布包移除未获授权的规则前，不宜继续公开分发该快照。 |
| Kazumi / Venera 兼容适配层 | [Predidit/Kazumi](https://github.com/Predidit/Kazumi)、[venera-app/venera](https://github.com/venera-app/venera) | 两个应用上游声明 GPL-3.0。接口兼容不等于复制源码；需逐文件确认哪些是独立实现、哪些由上游改编，并履行适用许可证。原始 GPL 代码不能凭本仓库 MIT 声明改为 MIT。 |
| npm / Dart / Flutter 依赖 | `pnpm-lock.yaml`、`apps/mobile/pubspec.lock` | 各自许可；发布前生成依赖清单与通知、核对实际打包范围。 |
| 视频、漫画、小说、封面和弹幕 | 各内容来源及权利人 | 本项目不因此取得第三方作品版权。仅使用有权访问的内容，项目许可不授权复制、转载或再分发媒体。 |

这个清单记录当前能核实的来源，并非完整合规认证。发布前维护者应补充
精确上游版本/提交、版权声明和实际分发包清单，解决 Venera 规则与
GPL 改编边界，再决定商业化内容。未验证内容不应承诺可商业使用。
