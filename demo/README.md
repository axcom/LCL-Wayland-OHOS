TyControls v3.0.5 中的 demo 例子。



直接编译x86_64指令示例：

```
F:\Lazarus48_fpc331\fpc\bin\x86_64-win64\fpc.exe -B  ^
-dOHOS -Tohos -Px86_64 -XPx86_64-ohos- ^
-Mobjfpc -Sh -FcUTF8 -O2 -gl ^
-fPIC -dLCL -dLCLwayland -dCD_Wayland -dUseCThreads -dBGRABITMAP_BGRAPIXEL ^
-FiF:\Lazarus48_fpc331\lazarus\lcl\include ^
-Fu..\wayland ^
-FuF:\Lazarus48_fpc331\bgrabitmap-11.6.6\bgrabitmap ^
-FuF:\Lazarus48_fpc331\TyControls-3.0.5\source ^
-FuF:\Lazarus48_fpc331\lazarus\lcl\units\x86_64-ohos ^
-FuF:\Lazarus48_fpc331\lazarus\components\lazutils\lib\x86_64-ohos ^
-FuF:\Lazarus48_fpc331\lazarus\components\freetype\lib\x86_64-ohos ^
-FlF:\Huawei\DevEcoStudio\sdk\default\openharmony\native\sysroot\usr\lib\x86_64-linux-ohos ^
-k--sysroot=F:\Huawei\DevEcoStudio\sdk\default\openharmony\native\sysroot ^
-k-LF:\Huawei\DevEcoStudio\sdk\default\openharmony\native\sysroot\usr\lib ^
-k--export-dynamic -k"--eh-frame-hdr" ^
-FUbuild\lib_x86_64  ^
 demo.lpr
```

编译 arm64, 修改第2行为 ：

```
-dOHOS -Tohos -Paarch64 -XPaarch64-ohos- ^
```

