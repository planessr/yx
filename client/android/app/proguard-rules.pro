# 萤讯：别把反射用到的东西裁掉

# Flutter 引擎
-keep class io.flutter.** { *; }
-keep class io.flutter.plugins.** { *; }
-dontwarn io.flutter.**

# 插件自己声明的规则已经随 AAR 带进来，这里只兜底
-keep class com.cloudwebrtc.webrtc.** { *; }
-keep class org.webrtc.** { *; }
-keep class com.baseflow.** { *; }
-keep class com.lykhonis.** { *; }
-keep class xyz.luan.** { *; }

# Kotlin 协程、okhttp 常见告警，压掉别让构建失败
-dontwarn okhttp3.**
-dontwarn okio.**
-dontwarn kotlinx.**
-dontwarn org.slf4j.**

# 保留行号信息，线上崩溃还能看
-keepattributes SourceFile,LineNumberTable
-renamesourcefileattribute SourceFile
