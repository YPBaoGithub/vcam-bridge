package com.vcam.test;

import android.app.Activity;
import android.content.Context;
import android.content.pm.PackageManager;
import android.graphics.SurfaceTexture;
import android.hardware.camera2.CameraCaptureSession;
import android.hardware.camera2.CameraCharacteristics;
import android.hardware.camera2.CameraDevice;
import android.hardware.camera2.CameraManager;
import android.hardware.camera2.CaptureRequest;
import android.os.Bundle;
import android.os.Handler;
import android.os.HandlerThread;
import android.util.Log;
import android.view.Gravity;
import android.view.Surface;
import android.view.TextureView;
import android.view.ViewGroup;
import android.widget.LinearLayout;
import android.widget.TextView;

import java.util.Arrays;
import java.util.Collections;

/**
 * Minimal Camera2 test client for vcam-route-a.
 *
 * - If intent extra "camera_id" is present, open that camera.
 * - Otherwise auto-select the first camera whose LENS_FACING == FRONT and log it.
 *
 * Uses TextureView forced to 640x480 because the external camera only accepts
 * a limited set of sizes.
 */
public class MainActivity extends Activity implements TextureView.SurfaceTextureListener {
    private static final String TAG = "VcamTest";
    private static final int PREVIEW_W = 640;
    private static final int PREVIEW_H = 480;

    private TextureView textureView;
    private TextView status;
    private CameraManager cameraManager;
    private CameraDevice cameraDevice;
    private CameraCaptureSession session;
    private Surface previewSurface;
    private HandlerThread bgThread;
    private Handler bgHandler;
    private boolean surfaceReady = false;
    private boolean opening = false;
    private boolean autoSelect = false;
    private String camId;

    @Override
    protected void onCreate(Bundle savedInstanceState) {
        super.onCreate(savedInstanceState);
        String extra = getIntent().getStringExtra("camera_id");
        if (extra != null && extra.length() > 0) {
            camId = extra;
        } else {
            autoSelect = true;
        }

        LinearLayout root = new LinearLayout(this);
        root.setOrientation(LinearLayout.VERTICAL);
        status = new TextView(this);
        status.setGravity(Gravity.CENTER);
        status.setTextSize(18f);
        status.setText(autoSelect ? "selecting front camera ..." : ("opening camera " + camId + " ..."));
        root.addView(status, new LinearLayout.LayoutParams(
                ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT));
        textureView = new TextureView(this);
        textureView.setSurfaceTextureListener(this);
        root.addView(textureView, new LinearLayout.LayoutParams(
                ViewGroup.LayoutParams.MATCH_PARENT, 0, 1f));
        setContentView(root);

        bgThread = new HandlerThread("vcam-test");
        bgThread.start();
        bgHandler = new Handler(bgThread.getLooper());
        cameraManager = (CameraManager) getSystemService(Context.CAMERA_SERVICE);

        try {
            String[] ids = cameraManager.getCameraIdList();
            Log.i(TAG, "camera list: " + Arrays.toString(ids));
            for (String id : ids) {
                try {
                    CameraCharacteristics c = cameraManager.getCameraCharacteristics(id);
                    Integer facing = c.get(CameraCharacteristics.LENS_FACING);
                    Integer hw = c.get(CameraCharacteristics.INFO_SUPPORTED_HARDWARE_LEVEL);
                    Log.i(TAG, "id=" + id + " facing=" + facing + " hwLevel=" + hw);
                } catch (Exception e) {
                    Log.w(TAG, "characteristics failed for " + id, e);
                }
            }
        } catch (Exception e) {
            Log.e(TAG, "list cameras failed", e);
        }

        if (checkSelfPermission("android.permission.CAMERA") != PackageManager.PERMISSION_GRANTED) {
            requestPermissions(new String[]{"android.permission.CAMERA"}, 100);
        }
    }

    @Override
    public void onRequestPermissionsResult(int requestCode, String[] permissions, int[] grantResults) {
        super.onRequestPermissionsResult(requestCode, permissions, grantResults);
        Log.i(TAG, "permission result: " + Arrays.toString(grantResults));
        if (requestCode == 100 && surfaceReady) {
            openCamera();
        }
    }

    @Override
    public void onSurfaceTextureAvailable(SurfaceTexture surfaceTexture, int width, int height) {
        surfaceTexture.setDefaultBufferSize(PREVIEW_W, PREVIEW_H);
        surfaceReady = true;
        openCamera();
    }

    @Override
    public void onSurfaceTextureSizeChanged(SurfaceTexture surfaceTexture, int width, int height) {
    }

    @Override
    public boolean onSurfaceTextureDestroyed(SurfaceTexture surfaceTexture) {
        surfaceReady = false;
        closeCamera();
        return true;
    }

    @Override
    public void onSurfaceTextureUpdated(SurfaceTexture surfaceTexture) {
    }

    private String pickFrontCamera() {
        try {
            String[] ids = cameraManager.getCameraIdList();
            for (String id : ids) {
                CameraCharacteristics c = cameraManager.getCameraCharacteristics(id);
                Integer facing = c.get(CameraCharacteristics.LENS_FACING);
                if (facing != null && facing == CameraCharacteristics.LENS_FACING_FRONT) {
                    Log.i(TAG, "auto-selected front camera: " + id);
                    return id;
                }
            }
        } catch (Exception e) {
            Log.e(TAG, "pickFrontCamera failed", e);
        }
        return null;
    }

    private void setStatus(final String s) {
        Log.i(TAG, "status: " + s);
        runOnUiThread(new Runnable() {
            @Override
            public void run() {
                status.setText(s);
            }
        });
    }

    private void openCamera() {
        if (cameraManager == null || opening || cameraDevice != null) {
            return;
        }
        if (checkSelfPermission("android.permission.CAMERA") != PackageManager.PERMISSION_GRANTED) {
            setStatus("no CAMERA permission");
            return;
        }
        if (autoSelect) {
            camId = pickFrontCamera();
            if (camId == null) {
                setStatus("no front camera found");
                return;
            }
        }
        opening = true;
        try {
            cameraManager.openCamera(camId, new CameraDevice.StateCallback() {
                @Override
                public void onOpened(final CameraDevice device) {
                    opening = false;
                    cameraDevice = device;
                    setStatus("opened " + camId);
                    startPreview(device);
                }

                @Override
                public void onDisconnected(final CameraDevice device) {
                    opening = false;
                    setStatus("disconnected");
                    device.close();
                }

                @Override
                public void onError(final CameraDevice device, final int error) {
                    opening = false;
                    setStatus("open error " + error);
                    device.close();
                }
            }, bgHandler);
        } catch (Exception e) {
            opening = false;
            Log.e(TAG, "openCamera failed", e);
            setStatus("openCamera failed: " + e);
        }
    }

    private void startPreview(final CameraDevice device) {
        try {
            SurfaceTexture st = textureView.getSurfaceTexture();
            if (st == null) {
                setStatus("surface texture null");
                return;
            }
            st.setDefaultBufferSize(PREVIEW_W, PREVIEW_H);
            previewSurface = new Surface(st);
            final CaptureRequest.Builder req =
                    device.createCaptureRequest(CameraDevice.TEMPLATE_PREVIEW);
            req.addTarget(previewSurface);
            req.set(CaptureRequest.CONTROL_MODE, CaptureRequest.CONTROL_MODE_AUTO);
            device.createCaptureSession(Collections.singletonList(previewSurface),
                    new CameraCaptureSession.StateCallback() {
                        @Override
                        public void onConfigured(final CameraCaptureSession s) {
                            session = s;
                            try {
                                s.setRepeatingRequest(req.build(), null, bgHandler);
                                setStatus("streaming " + camId);
                            } catch (Exception e) {
                                Log.e(TAG, "setRepeatingRequest failed", e);
                                setStatus("streaming failed: " + e);
                            }
                        }

                        @Override
                        public void onConfigureFailed(final CameraCaptureSession s) {
                            setStatus("session configure failed");
                        }
                    }, bgHandler);
        } catch (Exception e) {
            Log.e(TAG, "startPreview failed", e);
            setStatus("preview failed: " + e);
        }
    }

    private void closeCamera() {
        if (session != null) {
            try {
                session.close();
            } catch (Exception e) {
            }
            session = null;
        }
        if (cameraDevice != null) {
            try {
                cameraDevice.close();
            } catch (Exception e) {
            }
            cameraDevice = null;
        }
        if (previewSurface != null) {
            try {
                previewSurface.release();
            } catch (Exception e) {
            }
            previewSurface = null;
        }
    }

    @Override
    protected void onDestroy() {
        closeCamera();
        if (bgThread != null) {
            bgThread.quitSafely();
        }
        super.onDestroy();
    }
}
