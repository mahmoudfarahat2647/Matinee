# youtubedl-android and Jackson look classes up by name.
-keep class com.yausername.** { *; }
-keep class com.fasterxml.jackson.** { *; }
-dontwarn java.beans.**
-dontwarn org.w3c.dom.bootstrap.**
# commons-compress, which unpacks Python and FFmpeg, creates these by class.
-keep class org.apache.commons.compress.archivers.zip.** { *; }
