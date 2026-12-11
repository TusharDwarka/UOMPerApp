# AGP 9's R8 strips Room's generated *_Impl classes, which are created by
# reflection: WorkManager (used by plugins) then crashes the app on launch.
-keep class * extends androidx.room.RoomDatabase { <init>(); }
-keep class androidx.work.impl.** { *; }
