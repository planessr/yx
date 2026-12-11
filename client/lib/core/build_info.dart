/// 构建信息：由打包脚本写入，值是这次构建对应提交的短哈希。
/// 本地调试保持 dev，永远不会被认为比线上新。
const String kBuildSha = 'dev';

/// 展示用的版本号：只显示哈希，不用语义版本
String get buildVersionText => kBuildSha == 'dev' ? '本地版' : kBuildSha;
