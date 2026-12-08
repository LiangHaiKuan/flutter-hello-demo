plugins {
    id("com.android.application")
    id("kotlin-android")
    // The Flutter Gradle Plugin must be applied after the Android and Kotlin Gradle plugins.
    id("dev.flutter.flutter-gradle-plugin")
}

android {
    namespace = "com.xyris.a4_ota_demo"
    compileSdk = flutter.compileSdkVersion
    ndkVersion = flutter.ndkVersion

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }

    kotlinOptions {
        jvmTarget = JavaVersion.VERSION_17.toString()
    }

    // 固定发布签名：签名库进仓库（ci/ota-release.jks），
    // 否则云端每次 CI 都换一把随机 debug 密钥，现场每更新一版都要先卸载再装。
    // 注意 file() 的基准目录是 android/app，路径要往上前两层。
    signingConfigs {
        create("release") {
            storeFile = file("../../ci/ota-release.jks")
            storePassword = "ota2026pass"
            keyAlias = "ota"
            keyPassword = "ota2026pass"
        }
    }

    defaultConfig {
        applicationId = "com.xyris.a4_ota_demo"
        minSdk = flutter.minSdkVersion
        targetSdk = flutter.targetSdkVersion
        versionCode = flutter.versionCode
        versionName = flutter.versionName
        // 只打真机架构，砍掉 x86/x86_64（模拟器用）。
        // 光靠命令行 --target-platform 压不掉插件 AAR 里自带的 x86 so，这里写死。
        ndk {
            abiFilters += listOf("armeabi-v7a", "arm64-v8a")
        }
    }

    buildTypes {
        release {
            signingConfig = signingConfigs.getByName("release")
            isMinifyEnabled = true
            isShrinkResources = true
        }
    }
}

flutter {
    source = "../.."
}
