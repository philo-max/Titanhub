# 下载托管方案（待维护者批准开通）

以 [GitHub Releases](https://github.com/philo-max/Titanhub/releases/latest)
为唯一正式版本源。大陆镜像只复制批准发布的原始字节，不重新签名、不二次打包。

- 推荐：腾讯云 COS 中国大陆地域标准存储，使用对象下载链接。小规模先测
  连通性，确认是否需要 CDN、备案域名和更大流量额度后再扩容。
  [上传下载说明](https://cloud.tencent.com/document/product/436/30740)，
  [计费说明](https://cloud.tencent.com/document/product/436/16871)。
- Gitee 普通项目单附件上限 100M；当前 v1.1.7 APK 123,091,249 字节、EXE
  135,028,491 字节，两者无法原样作为普通 Release 单附件上传。
  [官方限制](https://help.gitee.com/repository/release/create)。
- 阿里 OSS 是同类备选，按存储、请求及外网下载流量计费。
  [官方说明](https://help.aliyun.com/zh/oss/billing/)。

v1.1.7 主要两件合计约 258 MB，每 1000 次各下载一份产生约 258 GB
下行流量（未含失败重试）。开通前需确定预算并配置监控/告警和访问保护，
资费告警不代表硬性限额。先用单个测试对象验证中国大陆访问与完整下载，
测试完成前不应在官网显示镜像地址。

发布验收：从 GitHub 取得原始包 → 计算 SHA-256 → 上传到带版本号的路径 →
从镜像完整下载并重算哈希 → 核对 Android 签名证书（Windows 签名如适用） →
在官网显示日期、版本、大小、哈希、镜像和官方 GitHub 链接。不要使用
未经核验的第三方 GitHub 代理，不把 GitHub token、签名私钥或密码放到 CDN。

当前尚未开通/购买托管，没验证大陆可达性；不能把规划当成已上线镜像。
