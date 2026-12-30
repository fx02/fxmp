# JNA finds these by name, from its own native code and by reflection.
-keep class com.sun.jna.** { *; }
-keep class * extends com.sun.jna.** { *; }
-keep class hr.pvt.fxmp.core.** { *; }
-dontwarn java.awt.**
# Called from Rust by name.
-keep class hr.pvt.fxmp.Native { *; }
