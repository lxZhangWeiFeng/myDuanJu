# 本仓库打包与 Release 流程

适用于 `lxZhangWeiFeng/myDuanJu`，以 [3.0.17+137 的成功发布](releases/3.0.17-137.md)为参考。下次执行前仍需检查远程状态、工作流和仓库权限，不能直接复用旧版本号、构建号、提交 SHA 或运行 ID。

## 默认发布约定

- 用户未指定其他目标时，沿用 Android 三种 ABI APK、Windows x64 安装版和便携版，共 5 个安装包；公开仓库不内置站源。
- 未完成对应平台实机验证时，标为“开发快照”，创建公开可见、非草稿的 Pre-release，不设为 Latest。
- 代码推送到新的 `release/<版本号>-<构建号>` 分支，不直接推送 `main` 或 `master`。
- 版本标题使用 `pubspec.yaml` 的完整版本号，如 `3.0.17+137`；标签使用 `app-v3.0.17-137`。
- Release 正文必须展示本次完整更新内容，不能只提供提交列表、CHANGELOG 链接或 Actions 附件。
- `.github/workflows/test-build.yml` 只编译并上传 Actions artifacts，不会自动创建 Release；构建成功后还必须下载产物并创建 Release。
- `.github/workflows/build.yml` 的准备作业限制 `Xanerix/guoapp` 且要求 `main`。在当前规则未修改前，不将其作为本仓库的发布入口。
- 不因默认分支仍指向旧发布分支而从默认分支构建；始终显式指定新发布分支和最终提交 SHA。

## 1. 检查改动与版本

1. 检查工作区、暂存区、当前分支、远程和已有提交，确认本次应包含的全部改动及是否存在敏感文件。
2. 同时递增 `pubspec.yaml` 的补丁版本号和构建号。若当前仍为 `3.0.17+137`，下一次默认为 `3.0.18+138`，但须先核对实际版本和远程发布状态。
3. 在 GitHub 检查目标 Release 和 tag 均不存在。认证、网络或权限错误不能当成“不存在”。此前出包即使失败、未发布 Release，也不能复用已用于编译的版本号或构建号；重新编译须再次递增。
4. 将 `CHANGELOG.md` 的相关 `Unreleased` 内容整理到唯一的完整版本标题下，每版不超过 3500 字，保留开发快照和对应平台实机测试提醒。不要将后续改动补入已发布版本的记录。
5. 展示逻辑内聚的提交拆分方案，确认后再提交。版本和发布资料可独立使用 `build(release)` 提交。

## 2. 发布前检查

使用项目要求的 Flutter、Dart、Go 工具链，先运行：

```sh
dart format --output=none --set-exit-if-changed lib test
dart analyze --fatal-infos lib test
flutter test --dart-define=DISABLE_REMOTE_IMAGES=true
flutter test --dart-define=DISABLE_REMOTE_IMAGES=true --dart-define=ONLY_HONGGUO=true
(cd native && go test -race ./...)
git diff --check
```

Go 改动还需检查 `gofmt`。不为 UI 改动新增单元测试，界面需让用户在实际设备打开检查。

若全仓格式检查发现既有问题，应确认这些文件未被本次修改，单独记录；不能静默忽略失败，也不顺带扩大格式化范围。本次修改的文件必须通过格式检查。其他失败应先定位并处理，不能把“构建成功”当作测试已通过。

## 3. 提交与推送

在仓库根目录使用以下变量。后续命令应在同一 Bash shell 中按阶段执行，每一阶段验证通过后再继续：

```sh
REPO=lxZhangWeiFeng/myDuanJu
VERSION="$(python3 -c "from pathlib import Path; print(next(line.split(':', 1)[1].strip() for line in Path('pubspec.yaml').read_text().splitlines() if line.startswith('version:')))")"
BRANCH="release/${VERSION/+/-}"
TAG="app-v${VERSION/+/-}"
```

创建新发布分支，按已确认方案提交，再推送该分支。不要强制推送、改写既有提交或移动已发布标签。确认工作区干净，并记录最终完整 SHA：

```sh
git push --set-upstream origin "$BRANCH"
SHA="$(git rev-parse HEAD)"
git ls-remote origin "refs/heads/$BRANCH"
```

远程分支 SHA 必须与 `$SHA` 一致。发布后补充文档可以另起提交，但不能移动已经发布的 tag，也无需仅为文档重新打包。

## 4. 启动并跟踪构建

由仓库所有者使用已授权的 GitHub CLI 登录态执行，不在文件或日志中写入令牌、签名私钥或密码。Android 必须继续使用固定签名，相关配置见 [开发指南](../DEVELOPMENT.md#android-和-windows-自测包)。

再次确认目标版本尚未发布后，仅触发一次：

```sh
gh workflow run test-build.yml --repo "$REPO" --ref "$BRANCH" \
  -f platform=all -f android_abi=all -f bundle_hongguo=false

gh run list --repo "$REPO" --workflow test-build.yml \
  --branch "$BRANCH" --commit "$SHA" --event workflow_dispatch \
  --json databaseId,number,headSha,headBranch,status,conclusion,url
```

记录唯一匹配的 `databaseId` 为 `RUN_ID`、`number` 为 `RUN_NUMBER`。刚触发后可能尚未列出，应等待并查询，不要重复触发。不要使用“最新一次运行”代替提交 SHA 精确匹配，也不要在消耗过版本号后直接使用 GitHub 的重新运行来重编同一版本。

```sh
gh run watch "$RUN_ID" --repo "$REPO" --compact --interval 30 --exit-status
gh run view "$RUN_ID" --repo "$REPO" \
  --json headSha,headBranch,status,conclusion,url,jobs
```

必须确认：

- 运行的 `headSha` 就是 `$SHA`；Android 与 Windows 作业均成功。
- Android 的 `Verify WYKDJ APK signing certificate` 步骤成功；不能临时换签名绕过失败。
- 两个平台均已成功上传 artifacts。工作流仍在运行、失败、取消或跳过时，不发布为成功版本。

## 5. 下载并核对安装包

```sh
WORK="$(mktemp -d "${TMPDIR:-/tmp}/wykdj-release.XXXXXX")"
gh run download "$RUN_ID" --repo "$REPO" \
  --name android-test-apks --dir "$WORK/assets/android"
gh run download "$RUN_ID" --repo "$REPO" \
  --name windows-x64-test-packages --dir "$WORK/assets/windows"
```

默认预期文件为：

- `guoapp-${VERSION}-test-${RUN_NUMBER}-arm64-v8a.apk`
- `guoapp-${VERSION}-test-${RUN_NUMBER}-armeabi-v7a.apk`
- `guoapp-${VERSION}-test-${RUN_NUMBER}-x86_64.apk`
- `guoapp-${VERSION}-test-${RUN_NUMBER}-windows-x64-setup.exe`
- `guoapp-${VERSION}-test-${RUN_NUMBER}-windows-x64.zip`

核对文件数量、版本、运行号和非零大小；检查 APK、ZIP 可完整解压，APK 含对应 ABI 的 `libduanju_core.so`，Windows 便携包含 `guoapp.exe` 和 `duanju_core.dll`，EXE 有有效的可执行文件头。记录每个文件的字节数和 SHA-256。

Actions artifacts 当前保留 7 天，不能当成持久发行渠道。不要将临时目录、临时 SDK 路径或本次操作临时脚本作为下次执行的依赖。

## 6. 发布 Release 并验证

从 `$SHA` 对应的 `CHANGELOG.md` 提取 `$VERSION` 的完整一节，制作 `$WORK/notes.md`，内容包含：

1. 版本、提交链接和完整更新内容。
2. 开发快照说明、对应平台实机验证提醒。
3. 各安装包适用设备、不内置站源说明，以及 Windows 便携版保留 `userdata` 的提示。
4. 本次构建链接、真实的测试结果及跳过项；不提供的平台需明确说明。

再核查目标 tag 和 Release 不存在，然后将这次运行的 5 个安装包直接附到 Release：

```sh
gh release create "$TAG" \
  "$WORK"/assets/android/*.apk \
  "$WORK"/assets/windows/*.exe \
  "$WORK"/assets/windows/*.zip \
  --repo "$REPO" --target "$SHA" \
  --prerelease --latest=false \
  --title "WYKDJ ${VERSION} 开发快照 · Android / Windows" \
  --notes-file "$WORK/notes.md"
```

必须指定 `--target "$SHA"`，不能让 tag 默认落到旧默认分支。若上传或发布命令中断，先查询 Release 的真实状态，必要时恢复同一批已生成文件的上传；不要直接重编、覆盖已有安装包、删除发行版或重建标签。

完成后检查：

```sh
gh release view "$TAG" --repo "$REPO" \
  --json tagName,url,isDraft,isPrerelease,targetCommitish,body,assets
gh api "repos/$REPO/releases/tags/$TAG" \
  --jq '.assets[] | {name,size,state,digest,browser_download_url}'
git ls-remote origin "refs/heads/$BRANCH" "refs/tags/$TAG"
```

Release 必须公开可访问、非草稿、含完整更新说明和全部附件；tag 指向构建提交。若分支随后有文档提交，按发布时记录的 SHA 验证 tag，不移动 tag 来追赶分支。将附件名、大小与本地文件核对，比较 GitHub 返回的 SHA-256；缺少远程摘要时重新下载附件计算比较。不能将 Pre-release 标记视为已经完成实机验证。

## 7. 固定留档与交付

- 每次出包在 `docs/releases/<版本号>-<构建号>.md` 留一份记录。构建失败或取消也要记下已消耗的版本和运行链接，避免下次复用。
- 成功记录包含仓库、分支、完整 SHA、版本、tag、构建参数、运行 ID/编号/链接、Release 链接、产物名/大小/SHA-256、检查结果及待实机验证项。
- 发布记录属于构建后的资料，可以后续独立提交，不改写已经发布的 tag。新增文档是否已 commit/push 必须向用户说清楚，未推送不能宣称 GitHub 已保存这些文档。
- 最终回复提供 Release 和 Actions 链接，说明提交推送状态、版本、可下载平台、站源情况、测试结果和开发快照限制。

本文件是可复用的人工／代理操作流程，不是新增的自动发布工作流。
