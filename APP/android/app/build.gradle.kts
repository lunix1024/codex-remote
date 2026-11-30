plugins {
    id("com.android.application")
    // Flutter 插件在 Android 插件之后应用，沿用 SDK 生成的构建顺序。
    id("dev.flutter.flutter-gradle-plugin")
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

    buildTypes {
        release {
            // 首版供个人直接安装，使用本机调试签名；正式分发前替换为自有签名配置。
            signingConfig = signingConfigs.getByName("debug")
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
