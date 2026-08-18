# Task 2 设计:JWT 鉴权 + 三角色权限

> 日期:2026-08-18 · 状态:已确认

---

## 1. 目标

1. 注册 / 登录(用户名 + 密码);
2. 密码安全存储(不存明文);
3. JWT 令牌签发与校验;
4. 三角色权限:customer / agent / admin;
5. CLI 工具创建 agent / admin(普通注册只能创建 customer)。

## 2. 安全设计

### 密码存储:pbkdf2 + 随机盐(标准库)

- 每密码 16 字节随机盐;存储格式 `pbkdf2_sha256$迭代次数$盐hex$哈希hex`;
- 校验用 `hmac.compare_digest` 防时序攻击;
- 不用 passlib(维护不活跃,对 Python 3.14 支持差)。

### JWT:无状态令牌,payload 最少化

- payload 只放 sub / role / iat / exp;
- `create_access_token` 支持 `expires_minutes` 覆盖,便于测试过期令牌。

### 依赖注入做鉴权

- `get_current_user`:解令牌 → 校验 → 查库 → 返回 User,失败 401;
- `require_roles(*roles)`:工厂返回依赖,角色不够 403;
- 权限逻辑与业务解耦,可组合、可测试。

## 3. API

| 方法 | 路径 | 权限 | 说明 |
| --- | --- | --- | --- |
| POST | /api/auth/register | 公开 | 注册(默认 customer),返回 token |
| POST | /api/auth/login | 公开 | 登录 |
| GET | /api/auth/me | 已登录 | 当前用户 |
| GET | /api/users | admin | 用户列表(角色守卫靶子) |

错误码:401 未登录/令牌无效、403 角色不足、409 用户名重复、422 参数不合法。

## 4. 测试设计

密码哈希/校验、注册(201/默认角色/token)、重名 409、登录 200/401、无令牌 401、
过期令牌 401、角色守卫(admin 200 / customer 403)。

`client` fixture 复用 db_session,通过 `app.dependency_overrides[get_db]` 注入。

## 5. 验收标准

1. pytest 全绿(SQLite);
2. `python -m scripts.create_user --username admin --password xxx --role admin` 可用;
3. 四个接口行为正确;
4. PG 可用时全量复跑通过;
5. 提交:`feat: jwt auth with user roles`。