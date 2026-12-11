/// 由打包脚本写入：这次构建对应提交的短哈希
const String kBuildSha = '444a9f0';

String get buildVersionText => kBuildSha == 'dev' ? '本地版' : kBuildSha;
