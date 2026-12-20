// 快享 Quick Share · Flutter Android app 模块
//
// CI 流程：flutter create --platforms=android,windows ... 生成工程后，
// 用本目录覆盖 android/ 下同名文件（settings/build/gradle.properties 等由 flutter create 提供）。
plugins {
    id("com.android.application")
    id("kotlin-android")
    // Flutter Gradle Plugin 必须在 Android / Kotlin 插件之后应用
    id("dev.flutter.flutter-gradle-plugin")
}

android {
    namespace = "com.quickshare.quickshare_app"
    compileSdk = 36
    ndkVersion = flutter.ndkVersion

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }

    defaultConfig {
        minSdk = 24
        targetSdk = 36
        versionCode = 10000
        versionName = "1.0.0"
    }

    buildFeatures {
        // AGP 9 默认关闭自定义 resValue，打开以支持 flavor 的 qs_flavor
        resValues = true
    }

    flavorDimensions += "device"
    productFlavors {
        create("phone") {
            dimension = "device"
            applicationId = "com.quickshare.app"
            resValue("string", "qs_flavor", "phone")
        }
        create("tv") {
            dimension = "device"
            applicationId = "com.quickshare.tv"
            resValue("string", "qs_flavor", "tv")
        }
    }

    buildTypes {
        getByName("release") {
            // 演示/内测：release 也用 debug 签名，便于直接安装（正式发布再配 keystore）
            signingConfig = signingConfigs.getByName("debug")
            isMinifyEnabled = false
            isShrinkResources = false
        }
    }

    packaging {
        resources.excludes += setOf(
            "META-INF/*.kotlin_module",
            "META-INF/DEPENDENCIES",
            "META-INF/LICENSE*",
            "META-INF/NOTICE*",
        )
    }

    lint {
        abortOnError = false
        checkReleaseBuilds = false
    }
}

kotlin {
    compilerOptions {
        jvmTarget.set(org.jetbrains.kotlin.gradle.dsl.JvmTarget.JVM_17)
    }
}

flutter {
    source = "../.."
}

dependencies {}
