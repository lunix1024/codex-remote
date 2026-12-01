import java.util.Properties

plugins {
    id("com.android.application")
    // Flutter 插件在 Android 插件之后应用，沿用 SDK 生成的构建顺序。
    id("dev.flutter.flutter-gradle-plugin")
}

// 本机和 GitHub Actions 都从同一个忽略文件读取签名配置；
// 密钥与口令不写入 Gradle 源码，也不上传到 Git 仓库。
val releaseKeyPropertiesFile = rootProject.file("key.properties")
val releaseKeyProperties = Properties().apply {
    if (releaseKeyPropertiesFile.isFile) {
        releaseKeyPropertiesFile.inputStream().use { load(it) }
    }
}

// 调试构建无需正式密钥；明确请求 release 时必须配置正式签名，
// 避免缺少凭据时悄悄生成 debug 签名或无法安装的未签名 APK。
val releaseRequested = gradle.startParameter.taskNames.any {
    it.contains("release", ignoreCase = true)
}
check(!releaseRequested || releaseKeyPropertiesFile.isFile) {
    "Release 构建缺少 android/key.properties，请按 APP/README.md 配置正式签名。"
}
if (releaseKeyPropertiesFile.isFile) {
    listOf("storeFile", "storePassword", "keyAlias", "keyPassword").forEach { property ->
        check(!releaseKeyProperties.getProperty(property).isNullOrBlank()) {
            "android/key.properties 缺少签名配置字段：$property"
        }
    }
    check(rootProject.file(releaseKeyProperties.getProperty("storeFile")).isFile) {
        "签名密钥文件不存在，请检查 android/key.properties 中的 storeFile。"
    }
}

android {
    namespace = "dev.codexremote.codex_remote"
    compileSdk = flutter.compileSdkVersion
    ndkVersion = flutter.ndkVersion

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }

    defaultConfig {
        // 独立应用编号，后续更新安装包时保持不变。
        applicationId = "dev.codexremote.codex_remote"
        // 最低和目标安卓版本跟随当前 Flutter SDK，避免维护重复的版本常量。
        minSdk = flutter.minSdkVersion
        targetSdk = flutter.targetSdkVersion
        // 版本号统一从 pubspec.yaml 读取；递增构建编号即可安装更新。
        versionCode = flutter.versionCode
        versionName = flutter.versionName
    }

    signingConfigs {
        if (releaseKeyPropertiesFile.isFile) {
            create("release") {
                // storeFile 以 android 目录为基准，确保本机和云端使用相同的相对路径。
                storeFile = rootProject.file(releaseKeyProperties.getProperty("storeFile"))
                storePassword = releaseKeyProperties.getProperty("storePassword")
                keyAlias = releaseKeyProperties.getProperty("keyAlias")
                keyPassword = releaseKeyProperties.getProperty("keyPassword")
            }
        }
    }

    buildTypes {
        release {
            // Release 只使用正式密钥；没有配置时保留 debug 构建能力，
            // release 请求由上面的检查明确拒绝。
            signingConfig = signingConfigs.findByName("release")
        }
    }
}

kotlin {
    compilerOptions {
        jvmTarget = org.jetbrains.kotlin.gradle.dsl.JvmTarget.JVM_17
    }
}

flutter {
    source = "../.."
}
