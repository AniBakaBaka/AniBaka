# 测试

在项目根目录运行核心回归测试和静态分析。

```sh
fvm flutter test --no-pub
fvm flutter analyze --no-pub
```

通用 DoH/ECH 与 Dio 测试维护于组织的 [ech_http](https://github.com/AniBakaBaka/ech_http)。

## 结构和保障范围

- `core/` 覆盖账号与凭证隔离、存储恢复、规则校验与执行、HLS 过滤、代理安全和模块循环依赖。
- `services/`：收藏与历史同步、源适配器生命周期与探针取消。
- `features/`：播放会话生命周期、进度持久化与换集状态隔离。
- `support/`：按需装配测试运行时依赖，共用模拟宿主与真实 TS 分片前缀。

目前没有 `integration_test/` 或 Golden 测试。`.github/scripts/tests/` 中的发布签名测试
保护签名验证与打包顺序，单独保留，不纳入 Flutter 测试耗时。

## 维护约定

优先保留保护核心流程或高损失故障的精简回归测试。
如果 `import_graph_test.dart` 报错，沿输出的依赖路径检查新增的导入。
例如，一起看链接处理器通过回调通知路由层打开房间，避免直接依赖弹窗。
