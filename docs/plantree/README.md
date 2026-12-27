# Plan Tree — 设计决策记录

这里只放**决策**：某个行为原本怎么工作、为什么改、改成什么、放弃了哪些方案。这些在 git diff 和 PR 描述里是散的，拼不回来。

PR 列表、版本进度、待办不放这里：PR 看 GitHub，进度看 `git log`，架构铁律看仓库根 `AGENTS.md`（冲突时以代码和 `AGENTS.md` 为准）。目录名 `plans` 是早期规划树留下的，里面现在只有决策。

## 怎么读
先看每篇开头的**状态**和**后续**：标着 Superseded 的整篇已作废，直接去读它指向的那篇；有「后续」的，里面列出的条目以后面那篇为准，其余照旧。

## 什么时候写
一个 PR 改了用户可见的行为、同步/配对/CloudKit 的规则，或者否决了一个看起来更顺手的方案时，在对应主题下新增 `plans/<主题>/decisions/NNNN-<slug>.md`（编号接着该目录往下排）。纯重构、文案、截图、版本号不写。

格式：

```markdown
# Decision NNNN — 一句话标题

- **日期**：YYYY-MM-DD　**状态**：Accepted　**PR**：#N

## 背景（原本的工作方式）
## 决策
## 备选与理由
## 影响
```

改了界面的 PR，在「背景」末尾放一张对比图，左边修改前、右边修改后；不改界面的不用放。存为 `plans/<主题>/images/NNNN-<slug>.webp`，编号与 decision 相同，尽量在 200 KB 以内，图下用一句话说明左右各是什么、在哪种设备上截的。仓库是公开的，图里只能用虚构数据，不能出现真实的日程、昵称或头像。

已有的 decision 正文不改写。结论变了就新写一篇，并在同一个 PR 里回头标记旧的那篇：
- 整篇作废：旧篇状态改成 `Superseded by [NNNN](文件名)`。
- 只改掉其中几条：旧篇状态后面加「部分已改（见后续）」，在状态下面加一行 `- **后续**：`，写清哪一条被哪一篇改成了什么。

编号在主题目录内唯一。合并前看一眼 main 上这个目录的最新编号，和别的分支撞了就改自己的，文件名、标题和引用一起改。CI 会跑 `Scripts/check-plantree.py`：编号重复、标题和文件名对不上、链接失效、主题表漏写、代码里引用了不存在的决策，都会报错。本地可以直接运行 `python3 Scripts/check-plantree.py`。

引用一篇决策时带上主题，比如代码注释里写 `notifications decision 0004`：每个主题都从 0001 编号，只写编号分不清是哪一篇。

2026 年 10 月之前的几篇（activity-feed、notifications 0001–0003、calendar-ux-fixes 0001–0002、comment-visibility 0001–0002、public-launch）是旧格式。里面的 `文件名:行号` 指向拆分前的大文件，现在按类型名搜索；提到的 roadmap、open-questions、topics 已经删除；各篇里的 `CLAUDE.md` 就是现在的 `AGENTS.md`。

## 主题
| 主题 | 范围 |
|------|------|
| [pairing-sync-integrity](plans/pairing-sync-integrity/decisions/) | 配对、解除配对、配对冲突、共享记录的保存与导入、重装恢复、邀请链接、同一 Apple ID 多台设备、增量同步 |
| [invitation-lifecycle](plans/invitation-lifecycle/decisions/) | 共同日程邀请：何时可邀、过期、撤销 |
| [comment-visibility](plans/comment-visibility/decisions/) | 评论红点、谁的日程能评论、日程改时间后评论保留、删除和编辑评论 |
| [activity-feed](plans/activity-feed/decisions/) | 「动态」tab 的内容与未读 |
| [notifications](plans/notifications/decisions/) | 静默推送、后台同步、本地通知、评论和邀请的可见推送 |
| [calendar-ux-fixes](plans/calendar-ux-fixes/decisions/) | 共同日程评论串、邀请乐观发送、日程归属哪一天、全天栏、双时区 |
| [ui-redesign](plans/ui-redesign/decisions/) | 视觉、身份颜色、头像、日视图布局、宽屏限宽 |
| [code-structure](plans/code-structure/decisions/) | 目录分层、依赖方向、测试 target |
| [docs-and-site](plans/docs-and-site/decisions/) | README 风格、截图来源 |
| [releases](plans/releases/decisions/) | 上架、语言与地区、评分请求、Mac DMG 分发 |
| [public-launch](plans/public-launch/decisions/) | 已归档：外部 TestFlight。介绍页现在在 ourdays.cn（`docs/site/`） |

新主题直接建目录，再在上表加一行。
