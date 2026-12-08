# ============================================================
# Release 构建的 R8 / ProGuard 保留规则
# 目的：开 minify + shrinkResources 把体积压下去，同时不把
#       扫码（MLKit）、TTS、音频、BLE 这些靠反射/SPI 加载的类剥掉。
# ============================================================

-keepattributes Signature, *Annotation*, EnclosingMethod, InnerClasses

# ---- 相机扫码：mobile_scanner + Google MLKit ----
-keep class dev.steenbakker.mobile_scanner.** { *; }
-keep class com.google.mlkit.** { *; }
-keep class com.google.android.gms.internal.mlkit_vision_barcode.** { *; }
-keep class com.google.android.gms.internal.mlkit_vision_common.** { *; }
-dontwarn com.google.mlkit.**
-dontwarn com.google.android.gms.**

# ---- 语音播报：flutter_tts ----
-keep class com.tundralabs.fluttertts.** { *; }

# ---- 提示音：audioplayers ----
-keep class xyz.luan.audioplayers.** { *; }

# ---- BLE：flutter_blue_plus ----
-keep class com.lib.flutter_blue_plus.** { *; }

# ---- 文件选择：file_picker ----
-keep class com.mr.flutter.plugin.filepicker.** { *; }

# ---- 分享：share_plus ----
-keep class dev.fluttercommunity.plus.share.** { *; }

# ---- 权限：permission_handler ----
-keep class com.baseflow.permissionhandler.** { *; }

# ---- Flutter 插件自动注册（防止插件被整体剥掉）----
-keep class io.flutter.plugins.GeneratedPluginRegistrant { *; }
-keep class * implements io.flutter.embedding.engine.plugins.FlutterPlugin { *; }
-keep class * implements io.flutter.embedding.engine.plugins.activity.ActivityAware { *; }
