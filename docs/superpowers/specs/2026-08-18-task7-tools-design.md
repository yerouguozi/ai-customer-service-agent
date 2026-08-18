# Task 7 设计:工具系统

> 日期:2026-08-18 · 状态:已确认

## 1. 目标

工具注册表(每行业可插拔)+ 三个只读工具(query_order / query_leave_balance / query_reimbursement_status)
+ 种子数据 + Agent 工具节点(规划 → 执行 → 格式化)+ 审查升级。

## 2. 关键设计

- ToolSpec(name / description / args_schema / handler);ToolRegistry 按行业 importlib 加载,进程级缓存;
- 工具 = 纯函数,LLM 只"调用"不"执行",安全且可单测;
- 工具节点三步:规划器选工具填参数 → handler 返回真实数据 → 格式化器说人话;
- 审查:tool_query 必须有 tool_calls;结果含 status 时状态值必须出现在回答;重试回 tool 节点;
- 种子数据:订单 3 条 / 员工 2 人 / 报销 2 笔,确定性可测。

## 3. 文件

- app/tools/{base,registry}.py
- industry_configs/{ecommerce,hr}/tools.py
- graph.py(tool 节点 + 审查 + 重试目标)
- tests/test_tools.py + test_agent.py 更新(FakeLLM 脚本化)

## 4. 验收

pytest 全绿(离线);配 Key 后问订单/年假返回真实数据;提交 feat: tool agents with seed data。