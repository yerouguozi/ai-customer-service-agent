# Task 10 设计:前端 + SSE 流式

> 日期:2026-08-18 · 状态:已确认

## 1. 目标

四页 React 前端(登录/聊天/工作台/评测)+ CORS + SSE 流式消息。

## 2. 设计语言

白底 + 浅灰 + 单一强调色(#4f46e5),系统字体,无渐变;导航按角色显示。

## 3. SSE

POST /api/sessions/{id}/messages/stream → event: start / delta / done。
消息完整生成后落库,SSE 分段下发(打字机效果);token 级流式列为后续优化。

## 4. 后端

main.py 挂 CORS(5173);sessions.py 加流式端点;测试补 CORS 预检 + SSE 事件流。

## 5. 前端

package.json / tsconfig / vite.config(代理 /api) + src{main,App,api,types,styles} + 4 pages。

## 6. 验收

后端 pytest 全绿;前端 npm run build 无 TS 报错;四页按角色可用;
提交 feat: frontend chat and workbench。