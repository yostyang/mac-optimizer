// 编译期签名证书配置（由 build.sh 在正式 Developer ID 构建时自动更新；开发模式默认本地自签名证书 SHA-1）
enum BuildSigning {
    static let certLeafSHA1 = "f84b9654f42df2c8bfdd75f7eaf123a7525d060c"
}
