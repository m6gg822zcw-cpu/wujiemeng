# 无间梦境 · 反推扩展接口 v1

在应用右上角选择「反推扩展 → 从文件导入」。扩展按列表顺序运行，可以多选导入、查看内容、切换启用状态或调整顺序。操作记录显示各阶段的应用结果。

v1.5.0 可导入「无间梦境 · 画师串来源」ZIP 并启用。它读取反推任务里的 NAI 生图模型，在分析阶段给模型提供五个网站及其适用版本，模型通过现有浏览器工具访问所选网站。v1.6.0 的法典菜单已经包含这些来源。

| 输入格式 | 识别方式 |
| --- | --- |
| 文本与 JSON 预设 | TXT，JSON 的 instructions、prompt、content、main_prompt，或 prompts 条目。存在 prompt_order 时采用最后一个顺序配置，跳过停用项。 |
| Skill | SKILL.md，或包含 SKILL.md 的 ZIP / .skill。会载入同目录 references 下的文本资料。 |
| JavaScript 插件 | 单个 JS 文件，带 source 的 JSON，或包含 manifest.json 与入口 JS 的 ZIP。 |

### ZIP 插件例子

把以下清单保存为 manifest.json，将 JS 放在它指定的位置后一起压缩。

~~~json
{
  "apiVersion": 1,
  "kind": "plugin",
  "name": "构图观察",
  "hooks": ["analysis", "review"],
  "entry": "main.js"
}
~~~

~~~js
function analyze(input) {
  const ref = input.reference;
  if (!ref) return "按用户描述判断构图";
  return {
    phase: input.phase,
    orientation: ref.width > ref.height ? "横构图" : ref.width < ref.height ? "竖构图" : "方形",
    suggestion: "结合人物占比、留白与透视校正画面描述"
  };
}
~~~

| 字段 | 内容 |
| --- | --- |
| phase | analysis 为独立反推或优化的初始分析，review 为组装草案的复核，tags 为把用户描述转成场景 TAG |
| goal | 当前任务的用户描述 |
| reference | 当前参考图，没有时为 null。存在时提供宽高、最长边 512 的 JPEG dataURL、8 × 8 的 RGB 三元组数组 rgb8x8 |
| draft | 初始分析为空对象，复核时含草案提示词、参数与来源，转 TAG 时含选定配方的提示词 |
| 返回值 | 字符串或可序列化为 JSON 的值。也可返回 Promise。结果传给该阶段的模型。 |

插件在临时离线 Worker 中运行。单次执行限时 5 秒，输出上限 32000 个字符。单个导入文件与 ZIP 解压后读取的内容上限为 8 MB。预设和 Skill 的文本会随对应阶段请求发送给模型。应用内附有可运行、可导出的示例。

## 5.3 渐进反推

每批按当前启用状态读取扩展。分析阶段在画法分类前执行，复核阶段可为画风实测提供观察角度。结果会发送给相应的视觉模型和主模型，请只启用可信的扩展。争议复判的独立模型沿用无扩展的评分标准。只有一个合法调整操作时，无需发送规划请求。

渐进规划为追加要求、分析和复核分别分配 2000、1900 和 1600 个字符。同阶段短条目用不完的篇幅会让给长条目。操作记录区分已读取、已执行、截短、未调用以及实际送入规划的字符数。扩展不能改变提交上限或定稿标准。
