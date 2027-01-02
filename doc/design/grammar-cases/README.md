# 01.3 文法组合复现实验

[研究记录与结果解释](../grammar-composition.md)

本次环境为 Linux x86-64，Node.js 24.22.3、ometajs 4.0.0、ohm-js 17.5.0、Lean 4.19.0、Racket 8.16 CS。将本目录复制到临时工作区，在该副本执行以下命令。只需 Node、npm、lean 和 racket 已经在 PATH 中。

```sh
npm ci --ignore-scripts --no-audit --no-fund
sh check.sh
```

- [compare.cjs](compare.cjs) 同时测试 OMetaJS、Ohm 的继承、嵌套、同形竞争和短前缀。OMetaJS 运行其生成的 JS，只用于本地固定样例。旧依赖在 Node 24 上发出循环依赖警告。独立运行时可直接用 node compare.cjs。
- [Both.lean](Both.lean) 的输出应为 wrap:ref 与 wrap:x。Conflict.lean 和 Terms.lean 故意失败，分别检验外层宏细化错误与直接的候选歧义。Priority.lean 应得到 red。脚本在临时目录内编译这些文件，错误文本断言针对上述 Lean 版本。
- [both.rkt](both.rkt) 应输出 wrap:ref、wrap:red、wrap:x。conflict.rkt 故意触发重名导入错误。[reader.rkt](reader.rkt) 分别输出 red 和 ref。
- [Elite 语法模块](sdf3) 由编译器测试加载。Both 用来检查 (r) 的树，Conflict 用来检查 r 的两条推导。

脚本捕获三次预期失败，最后打印 All four runtime checks passed.。该实验只比较列出的具体机制，不能据此断言任意组合都安全。
