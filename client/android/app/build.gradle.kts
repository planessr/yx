import java.io.FileInputStream
import java.util.Properties

plugins {
    id("com.android.application")
    // The Flutter Gradle Plugin must be applied after the Android and Kotlin Gradle plugins.
    id("dev.flutter.flutter-gradle-plugin")
}

// 签名信息放在 android/key.properties，不提交到仓库。
// 本地没有这个文件时自动退回调试签名，保证 clone 下来就能跑。
val keystorePropertiesFile = rootProject.file("key.properties")
val keystoreProperties = Properties()
val hasReleaseKey = keystorePropertiesFile.exists()
if (hasReleaseKey) {
    FileInputStream(keystorePropertiesFile).use { keystoreProperties.load(it) }
}

android {
    namespace = "com.yingxun.app"
    compileSdk = flutter.compileSdkVersion

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }

    defaultConfig {
        applicationId = "com.yingxun.app"
        minSdk = flutter.minSdkVersion
        targetSdk = flutter.targetSdkVersion
        versionCode = flutter.versionCode
        versionName = flutter.versionName
    }

    signingConfigs {
        if (hasReleaseKey) {
            create("release") {
                storeFile = file(keystoreProperties.getProperty("storeFile"))
                storePassword = keystoreProperties.getProperty("storePassword")
                keyAlias = keystoreProperties.getProperty("keyAlias")
                keyPassword = keystoreProperties.getProperty("keyPassword")
            }
        }
    }

    // 只打 64 位这件事交给打包命令的 --target-platform android-arm64 控制，
    // 这里再写 abiFilters 会和 Flutter 插件自己设的冲突
    buildTypes {
        release {
            signingConfig = if (hasReleaseKey) {
                signingConfigs.getByName("release")
            } else {
                signingConfigs.getByName("debug")
            }
            isMinifyEnabled = true
            isShrinkResources = true
            proguardFiles(
                getDefaultProguardFile("proguard-android-optimize.txt"),
                "proguard-rules.pro"
            )
        }
    }

    // 插件（尤其是语音通话用的 WebRTC）会把自己的 32 位和模拟器库一起塞进来，
    // 手机用不上，这里直接从包里剔掉，能省几十兆
    packaging {
        jniLibs {
            excludes += setOf("lib/x86_64/**", "lib/armeabi-v7a/**")
            // 把 .so 也压进包里：装的时候系统会解压，下载体积能小好几兆
            useLegacyPackaging = true
        }
        resources {
            excludes += setOf(
                "META-INF/**/LICENSE.txt",
                "META-INF/*.version",
                "META-INF/com/android/build/**",
            )
        }
    }

    // 第三方插件自带的 lint 检查在部分 JDK 上会直接崩溃，与代码无关，打包时跳过
    lint {
        checkReleaseBuilds = false
        abortOnError = false
    }
}

kotlin {
    compilerOptions {
        jvmTarget = org.jetbrains.kotlin.gradle.dsl.JvmTarget.JVM_17
    }
}

dependencies {
    // 原生前台服务里的长连接用它，比 Flutter 后台 isolate 稳得多
    implementation("com.squareup.okhttp3:okhttp:4.12.0")
    implementation("androidx.core:core-ktx:1.13.1")
}

flutter {
    source = "../.."
}