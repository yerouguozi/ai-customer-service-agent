# Task 9 设计:评测系统

> 日期:2026-08-18 · 状态:已确认

## 1. 目标

离线评测(测试集 → 意图准确率/解决率/转人工精确率召回率)+ 在线评分(👍/👎 + 已解决)
+ 工单指标 + 指标 API + CLI。

## 2. 指标定义

- 意图准确率 = 预测正确 / 总数;
- 解决率 = passed / 总数(该转的转了,不该转的命中关键词且没转);
- 转人工精确率 = TP/(TP+FP),召回率 = TP/(TP+FN);
- 在线:好评率 / 已解决率 / 工单解决率 / 平均解决时长。

## 3. 迁移 0003

eval_runs + eval_results 两表;messages.resolved 列。

## 4. API

GET /api/evaluation/metrics(admin);POST /api/evaluation/run(admin);
POST /api/sessions/{id}/messages/{message_id}/rating(属主)。

## 5. 测试

指标数值精算(FakeLLM 迷你集)/ 落库 / 评分权限 / metrics 汇总 / admin 权限 / 迁移。

## 6. 验收

pytest 全绿;CLI 可复跑;提交 feat: evaluation harness and metrics。