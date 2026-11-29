# Release builds are shrunk by R8. Keep the BLE plugin intact: it carries the
# OBD-II link to the Vgate iCar Pro and can only be tested in a real car.
-keep class com.lib.flutter_blue_plus.** { *; }
