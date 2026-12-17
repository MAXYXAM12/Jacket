# 参与 Jacket

感谢你愿意改进 Jacket。提交代码前，请确认你有权贡献该代码，并且没有带入来源不明的源码、系数表、图标、字体、音频或许可证不兼容的依赖。

## 基本流程

1. 为变更建立独立分支。
2. 保持改动聚焦，避免同时重写无关模块。
3. 对 DSP 修改提供数值判据、测试输入和验证边界；不要只以“能播放”作为通过标准。
4. 运行 `swift build` 和 `swift run JacketChecks`。涉及真实硬件的功能另附人工测试结果。
5. 在 Pull Request 中说明行为变化、权限变化、外部依赖和测试情况。

## 第三方材料

- 新依赖必须记录项目地址、版本和许可证。
- 不要提交苹果账号数据、私有媒体、下载的第三方二进制或容器镜像。
- 参考其它项目的代码时，先确认许可证兼容，并保留必要的版权与修改声明。
- 不要直接复制 HQPlayer、Roon、Apple Music 等产品的私有资源。

## Developer Certificate of Origin

本项目采用 DCO 1.1，不通过 CLA 转让你的著作权。提交时使用：

```bash
git commit -s
```

这会在提交中添加 `Signed-off-by`，表示你确认以下声明：

```text
Developer Certificate of Origin
Version 1.1

Copyright (C) 2004, 2006 The Linux Foundation and its contributors.

Everyone is permitted to copy and distribute verbatim copies of this
license document, but changing it is not allowed.

Developer's Certificate of Origin 1.1

By making a contribution to this project, I certify that:

(a) The contribution was created in whole or in part by me and I have the
right to submit it under the open source license indicated in the file; or

(b) The contribution is based upon previous work that, to the best of my
knowledge, is covered under an appropriate open source license and I have
the right under that license to submit that work with modifications,
whether created in whole or in part by me, under the same open source
license (unless I am permitted to submit under a different license), as
indicated in the file; or

(c) The contribution was provided directly to me by some other person who
certified (a), (b) or (c) and I have not modified it.

(d) I understand and agree that this project and the contribution are
public and that a record of the contribution (including all personal
information I submit with it, including my sign-off) is maintained
indefinitely and may be redistributed consistent with this project or the
open source license(s) involved.
```

你贡献的内容按本项目的 GPL-3.0-or-later 许可证提供。你仍保留自己贡献部分的著作权。
