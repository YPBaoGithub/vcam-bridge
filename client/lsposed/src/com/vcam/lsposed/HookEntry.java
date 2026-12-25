package com.vcam.lsposed;

import android.hardware.camera2.CameraManager;
import android.util.Log;

import java.util.ArrayList;
import java.util.Arrays;
import java.util.Collections;
import java.util.HashSet;
import java.util.List;
import java.util.Set;

import de.robv.android.xposed.IXposedHookLoadPackage;
import de.robv.android.xposed.XC_MethodHook;
import de.robv.android.xposed.XposedHelpers;
import de.robv.android.xposed.callbacks.XC_LoadPackage;

/**
 * LSPosed module: in scoped apps, replace the physical front camera id "1"
 * with the virtual camera id "102" in CameraManager.getCameraIdList().
 */
public class HookEntry implements IXposedHookLoadPackage {
    private static final String TAG = "VcamHook";
    private static final String PHYSICAL_FRONT_ID = "1";
    private static final String VCAM_ID = "102";

    // Xiaomi's stock camera relies on its own camera-id mapping; replacing "1" breaks it.
    private static final Set<String> SKIP = new HashSet<String>(Arrays.asList(
            "com.vcam.bridge",
            "com.vcam.lsposed",
            "com.android.camera",
            "com.android.cameraextensions",
            "com.xiaomi.cameratools",
            "com.xiaomi.cameramind"));

    // LSPosed can report multiple package names per process; make sure we only hook once.
    private static final Set<Class<?>> HOOKED =
            Collections.synchronizedSet(new HashSet<Class<?>>());

    @Override
    public void handleLoadPackage(XC_LoadPackage.LoadPackageParam lpparam) throws Throwable {
        if (lpparam == null || lpparam.packageName == null) {
            return;
        }
        if (SKIP.contains(lpparam.packageName)) {
            return;
        }
        try {
            Class<?> cm = XposedHelpers.findClass(
                    "android.hardware.camera2.CameraManager", lpparam.classLoader);
            if (!HOOKED.add(cm)) {
                Log.i(TAG, "camera list hook already installed in " + lpparam.packageName);
                return;
            }
            XposedHelpers.findAndHookMethod(cm, "getCameraIdList", new XC_MethodHook() {
                @Override
                protected void afterHookedMethod(MethodHookParam param) throws Throwable {
                    Object result = param.getResult();
                    if (!(result instanceof String[])) {
                        return;
                    }
                    // Only expose the virtual camera while it is actually present.
                    // If the receiver/stream is not running, keep the physical front camera.
                    Object self = param.thisObject;
                    if (self instanceof CameraManager) {
                        try {
                            ((CameraManager) self).getCameraCharacteristics(VCAM_ID);
                        } catch (Throwable t) {
                            return;
                        }
                    }
                    String[] original = (String[]) result;
                    List<String> out = new ArrayList<String>();
                    for (String id : original) {
                        if (PHYSICAL_FRONT_ID.equals(id)) {
                            if (!out.contains(VCAM_ID)) {
                                out.add(VCAM_ID);
                            }
                        } else if (VCAM_ID.equals(id)) {
                            if (!out.contains(VCAM_ID)) {
                                out.add(VCAM_ID);
                            }
                        } else {
                            out.add(id);
                        }
                    }
                    if (!out.contains(VCAM_ID)) {
                        out.add(VCAM_ID);
                    }
                    String[] replaced = out.toArray(new String[0]);
                    Log.i(TAG, "camera list in " + lpparam.packageName + ": "
                            + Arrays.toString(original) + " -> " + Arrays.toString(replaced));
                    param.setResult(replaced);
                }
            });
            Log.i(TAG, "camera list hook installed in " + lpparam.packageName);
        } catch (Throwable t) {
            Log.e(TAG, "hook install failed in " + lpparam.packageName, t);
        }
    }
}
