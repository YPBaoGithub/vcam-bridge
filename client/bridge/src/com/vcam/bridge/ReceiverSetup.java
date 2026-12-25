package com.vcam.bridge;

import android.content.Context;

import java.io.BufferedReader;
import java.io.InputStream;
import java.io.InputStreamReader;
import java.io.OutputStream;

/**
 * Root-side setup for the receiver:
 *   1. push patched v4l2loopback .ko, patched external-camera HAL and vcam_writer to /data/local/tmp
 *   2. load the patched v4l2loopback (max_buffers=4)
 *   3. bind-mount the patched HAL over /vendor/lib64/camera.device-external-impl.so
 *   4. start the writer listening on 0.0.0.0:8899
 *   5. start the external camera provider (camera id 102)
 */
public class ReceiverSetup {
    public interface Listener {
        void onLog(String line);
        void onDone(boolean ok);
    }

    public static void start(final Context ctx, final Listener l) {
        new Thread(new Runnable() {
            @Override
            public void run() {
                boolean ok = setup(ctx, l);
                l.onDone(ok);
            }
        }, "receiver-setup").start();
    }

    private static boolean setup(Context ctx, Listener l) {
        try {
            l.onLog("[*] push assets to root device ...");
            if (!push(ctx, "bin/vcam_writer", "/data/local/tmp/vcam_writer", "755", l)) {
                return false;
            }
            if (!push(ctx, "patches/gki_v4l2loopback_fixed.ko",
                    "/data/local/tmp/vcam_loopback.ko", "644", l)) {
                return false;
            }
            if (!push(ctx, "patches/camera.device-external-impl.facing2.so",
                    "/data/local/tmp/cde.facing2.so", "644", l)) {
                return false;
            }
            if (!push(ctx, "patches/external_camera_config_270.xml",
                    "/data/local/tmp/extcfg_270.xml", "644", l)) {
                return false;
            }

            String script =
                    "set +e\n" +
                    "echo '[*] stop old provider/writer'\n" +
                    "setprop vendor.camera.extprovider.start 0 2>/dev/null\n" +
                    "stop vendor.camera.provider-ext 2>/dev/null\n" +
                    "pkill -x vcam_writer 2>/dev/null\n" +
                    "sleep 1\n" +
                    "echo '[*] load patched v4l2loopback'\n" +
                    "rmmod v4l2loopback 2>/dev/null\n" +
                    "insmod /data/local/tmp/vcam_loopback.ko max_buffers=4\n" +
                    "echo \"insmod_rc=$?\"\n" +
                    "for i in 1 2 3 4 5; do [ -e /dev/video2 ] && break; sleep 1; done\n" +
                    "ls -l /dev/video2 2>&1\n" +
                    "echo '[*] overlay patched HAL'\n" +
                    "chcon u:object_r:vendor_file:s0 /data/local/tmp/cde.facing2.so 2>&1\n" +
                    "mount --bind /data/local/tmp/cde.facing2.so " +
                    "/vendor/lib64/camera.device-external-impl.so 2>&1\n" +
                    "echo \"hal_mount_rc=$?\"\n" +
                    "echo '[*] overlay external camera config (sensor orientation 270)'\n" +
                    "chcon u:object_r:vendor_file:s0 /data/local/tmp/extcfg_270.xml 2>&1\n" +
                    "mount --bind /data/local/tmp/extcfg_270.xml " +
                    "/vendor/etc/external_camera_config.xml 2>&1\n" +
                    "echo \"cfg_mount_rc=$?\"\n" +
                    "echo '[*] start writer'\n" +
                    "rm -f /data/local/tmp/vcam_writer.log\n" +
                    "/data/local/tmp/vcam_writer --daemon --device /dev/video2 " +
                    "--width 640 --height 480 --format mjpeg --input tcp:8899 --bind 0.0.0.0\n" +
                    "sleep 1\n" +
                    "ps -A | grep vcam_writer || echo 'writer not running'\n" +
                    "echo '[*] start external camera provider'\n" +
                    "setprop vendor.camera.extprovider.start 1\n" +
                    "sleep 3\n" +
                    "getprop init.svc.vendor.camera.provider-ext\n" +
                    "dumpsys media.camera 2>/dev/null | head -8\n" +
                    "tail -4 /data/local/tmp/vcam_writer.log 2>/dev/null\n" +
                    "echo '[*] READY: sender connects to <this-ip>:8899'\n";

            // -M: run in the global mount namespace so the HAL bind mount is
            // visible to init-started services (external camera provider).
            Process p = new ProcessBuilder("su", "-M", "-c", script)
                    .redirectErrorStream(true).start();
            BufferedReader r = new BufferedReader(new InputStreamReader(p.getInputStream()));
            String line;
            while ((line = r.readLine()) != null) {
                l.onLog(line);
            }
            int rc = p.waitFor();
            l.onLog("[*] setup finished rc=" + rc);
            return rc == 0;
        } catch (Exception e) {
            l.onLog("[!] setup exception: " + e);
            return false;
        }
    }

    private static boolean push(Context ctx, String asset, String dest, String mode, Listener l)
            throws Exception {
        l.onLog("[*] push " + asset + " -> " + dest);
        Process p = new ProcessBuilder("su", "-M", "-c",
                "cat > " + dest + "; chmod " + mode + " " + dest).start();
        InputStream in = ctx.getAssets().open(asset);
        OutputStream out = p.getOutputStream();
        byte[] buf = new byte[65536];
        int n;
        while ((n = in.read(buf)) > 0) {
            out.write(buf, 0, n);
        }
        out.close();
        in.close();
        BufferedReader r = new BufferedReader(new InputStreamReader(p.getInputStream()));
        StringBuilder sb = new StringBuilder();
        String line;
        while ((line = r.readLine()) != null) {
            sb.append(line).append('\n');
        }
        int rc = p.waitFor();
        if (rc != 0) {
            l.onLog("[!] push failed rc=" + rc + " " + sb);
        }
        return rc == 0;
    }
}
