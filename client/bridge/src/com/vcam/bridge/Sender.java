package com.vcam.bridge;

import android.content.Context;
import android.graphics.ImageFormat;
import android.graphics.Rect;
import android.graphics.YuvImage;
import android.hardware.camera2.CameraCaptureSession;
import android.hardware.camera2.CameraCharacteristics;
import android.hardware.camera2.CameraDevice;
import android.hardware.camera2.CameraManager;
import android.hardware.camera2.CaptureRequest;
import android.media.Image;
import android.media.ImageReader;
import android.os.Handler;
import android.os.HandlerThread;

import java.io.ByteArrayOutputStream;
import java.io.IOException;
import java.io.OutputStream;
import java.net.InetSocketAddress;
import java.net.Socket;
import java.nio.ByteBuffer;
import java.util.Collections;

/**
 * Sender: opens the physical FRONT camera, converts YUV_420_888 preview frames to
 * JPEG and streams them as [u32 BE length][JPEG] over TCP to the receiver's
 * vcam_writer (port 8899).
 */
public class Sender {
    public interface Listener {
        void onLog(String msg);
        void onFrame(int bytes);
    }

    private static final int FRAME_W = 640;
    private static final int FRAME_H = 480;
    private static final int MIN_FRAME_INTERVAL_MS = 60; // ~16 fps

    private final Context appCtx;
    private final Listener listener;
    private final String host;
    private final int port;

    private HandlerThread camThread;
    private Handler camHandler;
    private CameraManager camManager;
    private CameraDevice cameraDevice;
    private CameraCaptureSession session;
    private ImageReader reader;
    private volatile String cameraId;

    private volatile boolean running;
    private volatile OutputStream netOut;
    private volatile Socket netSocket;
    private final Object netLock = new Object();
    private Thread netThread;
    private long lastProcessMs;
    private long framesSent;

    public Sender(Context ctx, String host, int port, Listener listener) {
        this.appCtx = ctx.getApplicationContext();
        this.listener = listener;
        this.host = host;
        this.port = port;
    }

    public void start() {
        running = true;
        camThread = new HandlerThread("sender-cam");
        camThread.start();
        camHandler = new Handler(camThread.getLooper());
        netThread = new Thread(new Runnable() {
            @Override
            public void run() {
                netLoop();
            }
        }, "sender-net");
        netThread.start();
        startCamera();
    }

    public void stop() {
        running = false;
        closeCamera();
        closeNet();
        if (netThread != null) {
            netThread.interrupt();
            netThread = null;
        }
        if (camThread != null) {
            camThread.quitSafely();
            camThread = null;
        }
        camHandler = null;
    }

    private void log(String s) {
        listener.onLog(s);
    }

    // ---------------- socket ----------------

    private void netLoop() {
        boolean loggedFailure = false;
        while (running) {
            if (netOut != null) {
                sleepQuietly(300);
                continue;
            }
            Socket s = null;
            try {
                s = new Socket();
                s.connect(new InetSocketAddress(host, port), 3000);
                s.setTcpNoDelay(true);
                OutputStream out = s.getOutputStream();
                synchronized (netLock) {
                    netSocket = s;
                    netOut = out;
                }
                log("connected to " + host + ":" + port);
                loggedFailure = false;
            } catch (Exception e) {
                if (s != null) {
                    try {
                        s.close();
                    } catch (Exception ignored) {
                    }
                }
                if (!loggedFailure) {
                    log("connect " + host + ":" + port + " failed: " + e);
                    loggedFailure = true;
                }
                sleepQuietly(1000);
            }
        }
    }

    private void sendFrame(byte[] jpeg) {
        if (!running || jpeg == null || jpeg.length == 0) {
            return;
        }
        OutputStream out = netOut;
        if (out == null) {
            return;
        }
        try {
            int len = jpeg.length;
            byte[] hdr = new byte[] {
                    (byte) (len >>> 24), (byte) (len >>> 16),
                    (byte) (len >>> 8), (byte) len
            };
            synchronized (netLock) {
                out.write(hdr);
                out.write(jpeg);
                out.flush();
            }
            framesSent++;
            listener.onFrame(len);
        } catch (IOException e) {
            log("send failed, reconnecting: " + e);
            closeNet();
        }
    }

    private void closeNet() {
        synchronized (netLock) {
            if (netOut != null) {
                try {
                    netOut.close();
                } catch (Exception ignored) {
                }
            }
            if (netSocket != null) {
                try {
                    netSocket.close();
                } catch (Exception ignored) {
                }
            }
            netOut = null;
            netSocket = null;
        }
    }

    private static void sleepQuietly(long ms) {
        try {
            Thread.sleep(ms);
        } catch (InterruptedException ignored) {
        }
    }

    // ---------------- camera ----------------

    private void startCamera() {
        try {
            camManager = (CameraManager) appCtx.getSystemService(Context.CAMERA_SERVICE);
            if (camManager == null) {
                log("no CameraManager");
                running = false;
                return;
            }
            String[] ids = camManager.getCameraIdList();
            String front = null;
            StringBuilder list = new StringBuilder();
            for (String id : ids) {
                list.append(id).append(' ');
                CameraCharacteristics c = camManager.getCameraCharacteristics(id);
                Integer facing = c.get(CameraCharacteristics.LENS_FACING);
                if (facing != null && facing == CameraCharacteristics.LENS_FACING_FRONT) {
                    front = id;
                    Integer orient = c.get(CameraCharacteristics.SENSOR_ORIENTATION);
                    log("front camera " + id + " sensorOrientation=" + orient);
                    break;
                }
            }
            log("camera ids: " + list.toString().trim());
            if (front == null) {
                log("no front camera on this device");
                running = false;
                return;
            }
            cameraId = front;
            log("using front camera id " + front + " at " + FRAME_W + "x" + FRAME_H);

            reader = ImageReader.newInstance(FRAME_W, FRAME_H, ImageFormat.YUV_420_888, 3);
            reader.setOnImageAvailableListener(new ImageReader.OnImageAvailableListener() {
                @Override
                public void onImageAvailable(ImageReader r) {
                    onImage(r);
                }
            }, camHandler);

            camManager.openCamera(front, new CameraDevice.StateCallback() {
                @Override
                public void onOpened(CameraDevice device) {
                    if (!running) {
                        device.close();
                        return;
                    }
                    cameraDevice = device;
                    openSession(device);
                }

                @Override
                public void onDisconnected(CameraDevice device) {
                    log("camera disconnected");
                    device.close();
                    cameraDevice = null;
                }

                @Override
                public void onError(CameraDevice device, int error) {
                    log("camera error " + error);
                    device.close();
                    cameraDevice = null;
                }
            }, camHandler);
        } catch (Exception e) {
            log("sender camera init failed: " + e);
            running = false;
        }
    }

    private void openSession(final CameraDevice device) {
        try {
            device.createCaptureSession(Collections.singletonList(reader.getSurface()),
                    new CameraCaptureSession.StateCallback() {
                        @Override
                        public void onConfigured(CameraCaptureSession s) {
                            session = s;
                            try {
                                CaptureRequest.Builder req =
                                        device.createCaptureRequest(CameraDevice.TEMPLATE_PREVIEW);
                                req.addTarget(reader.getSurface());
                                req.set(CaptureRequest.CONTROL_MODE,
                                        CaptureRequest.CONTROL_MODE_AUTO);
                                s.setRepeatingRequest(req.build(), null, camHandler);
                                log("camera " + cameraId + " streaming");
                            } catch (Exception e) {
                                log("setRepeatingRequest failed: " + e);
                            }
                        }

                        @Override
                        public void onConfigureFailed(CameraCaptureSession s) {
                            log("capture session configure failed");
                        }
                    }, camHandler);
        } catch (Exception e) {
            log("createCaptureSession failed: " + e);
        }
    }

    private void onImage(ImageReader r) {
        Image image = null;
        try {
            image = r.acquireLatestImage();
            if (image == null) {
                return;
            }
            long now = System.currentTimeMillis();
            if (now - lastProcessMs < MIN_FRAME_INTERVAL_MS) {
                return;
            }
            lastProcessMs = now;

            int w = image.getWidth();
            int h = image.getHeight();
            Image.Plane[] planes = image.getPlanes();
            ByteBuffer yBuf = planes[0].getBuffer();
            int yStride = planes[0].getRowStride();
            byte[] nv21 = new byte[w * h * 3 / 2];
            for (int row = 0; row < h; row++) {
                yBuf.position(row * yStride);
                yBuf.get(nv21, row * w, w);
            }
            ByteBuffer uBuf = planes[1].getBuffer();
            ByteBuffer vBuf = planes[2].getBuffer();
            int uvStride = planes[1].getRowStride();
            int uvPixel = planes[1].getPixelStride();
            int pos = w * h;
            for (int row = 0; row < h / 2; row++) {
                for (int col = 0; col < w / 2; col++) {
                    int off = row * uvStride + col * uvPixel;
                    nv21[pos++] = vBuf.get(off);
                    nv21[pos++] = uBuf.get(off);
                }
            }
            image.close();
            image = null;

            YuvImage yuv = new YuvImage(nv21, ImageFormat.NV21, w, h, null);
            ByteArrayOutputStream out = new ByteArrayOutputStream(128 * 1024);
            yuv.compressToJpeg(new Rect(0, 0, w, h), 70, out);
            sendFrame(out.toByteArray());
        } catch (Exception e) {
            log("frame failed: " + e);
        } finally {
            if (image != null) {
                try {
                    image.close();
                } catch (Exception ignored) {
                }
            }
        }
    }

    private void closeCamera() {
        try {
            if (session != null) {
                session.close();
            }
        } catch (Exception ignored) {
        }
        session = null;
        try {
            if (cameraDevice != null) {
                cameraDevice.close();
            }
        } catch (Exception ignored) {
        }
        cameraDevice = null;
        try {
            if (reader != null) {
                reader.close();
            }
        } catch (Exception ignored) {
        }
        reader = null;
    }
}
