package com.vcam.bridge;

import android.app.Activity;
import android.content.Intent;
import android.content.pm.PackageManager;
import android.os.Bundle;
import android.os.Handler;
import android.os.Looper;
import android.text.InputType;
import android.util.Log;
import android.view.View;
import android.view.WindowManager;
import android.widget.Button;
import android.widget.EditText;
import android.widget.LinearLayout;
import android.widget.RadioButton;
import android.widget.RadioGroup;
import android.widget.ScrollView;
import android.widget.TextView;

import java.net.Inet4Address;
import java.net.InetAddress;
import java.net.NetworkInterface;
import java.util.Enumeration;

public class MainActivity extends Activity {
    private static final String TAG = "VcamBridge";

    private final Handler main = new Handler(Looper.getMainLooper());
    private RadioButton senderRadio;
    private RadioButton receiverRadio;
    private LinearLayout senderPanel;
    private EditText ipEdit;
    private EditText portEdit;
    private Button startBtn;
    private Button stopBtn;
    private TextView statusView;
    private Sender sender;
    private boolean pendingStart = false;

    @Override
    protected void onCreate(Bundle savedInstanceState) {
        super.onCreate(savedInstanceState);
        getWindow().addFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON);
        setContentView(buildUi());
        Intent it = getIntent();
        if (it != null) {
            String mode = it.getStringExtra("mode");
            if ("receiver".equals(mode)) {
                receiverRadio.setChecked(true);
            } else if ("sender".equals(mode)) {
                senderRadio.setChecked(true);
            }
            String ip = it.getStringExtra("ip");
            if (ip != null) {
                ipEdit.setText(ip);
            }
            int port = it.getIntExtra("port", 0);
            if (port > 0) {
                portEdit.setText(String.valueOf(port));
            }
        }
    }

    private View buildUi() {
        ScrollView scroll = new ScrollView(this);
        LinearLayout root = new LinearLayout(this);
        root.setOrientation(LinearLayout.VERTICAL);
        root.setPadding(32, 32, 32, 32);
        scroll.addView(root);

        TextView title = new TextView(this);
        title.setText("Vcam Bridge");
        title.setTextSize(24f);
        root.addView(title);

        TextView hint = new TextView(this);
        hint.setText("发送端：在设备1上采集前置相机并发送。\n"
                + "接收端：在 root 设备上自动装载虚拟相机，并对局域网开放 8899 端口。\n"
                + "第三方 App 已默认加入 VcamHook 作用域（可在 LSPosed 管理器调整）；系统相机不支持该 hook。");
        hint.setTextSize(13f);
        hint.setPadding(0, 8, 0, 8);
        root.addView(hint);

        RadioGroup modeGroup = new RadioGroup(this);
        modeGroup.setOrientation(RadioGroup.HORIZONTAL);
        senderRadio = new RadioButton(this);
        senderRadio.setText("发送端（设备1）");
        receiverRadio = new RadioButton(this);
        receiverRadio.setText("接收端（root）");
        modeGroup.addView(senderRadio);
        modeGroup.addView(receiverRadio);
        senderRadio.setChecked(true);
        root.addView(modeGroup);

        senderPanel = new LinearLayout(this);
        senderPanel.setOrientation(LinearLayout.HORIZONTAL);
        TextView ipLabel = new TextView(this);
        ipLabel.setText("接收端 IP: ");
        ipEdit = new EditText(this);
        ipEdit.setHint("192.168.1.10");
        ipEdit.setInputType(InputType.TYPE_CLASS_TEXT);
        ipEdit.setMinWidth(260);
        TextView portLabel = new TextView(this);
        portLabel.setText(" 端口: ");
        portEdit = new EditText(this);
        portEdit.setText("8899");
        portEdit.setInputType(InputType.TYPE_CLASS_NUMBER);
        portEdit.setWidth(160);
        senderPanel.addView(ipLabel);
        senderPanel.addView(ipEdit);
        senderPanel.addView(portLabel);
        senderPanel.addView(portEdit);
        root.addView(senderPanel);

        TextView localIp = new TextView(this);
        localIp.setText("本机 IP: " + localIps());
        localIp.setTextSize(13f);
        root.addView(localIp);

        LinearLayout buttons = new LinearLayout(this);
        buttons.setOrientation(LinearLayout.HORIZONTAL);
        startBtn = new Button(this);
        startBtn.setText("开始");
        stopBtn = new Button(this);
        stopBtn.setText("停止");
        buttons.addView(startBtn);
        buttons.addView(stopBtn);
        root.addView(buttons);

        statusView = new TextView(this);
        statusView.setText("ready.");
        statusView.setTextSize(12f);
        statusView.setPadding(0, 12, 0, 0);
        root.addView(statusView);

        modeGroup.setOnCheckedChangeListener(new RadioGroup.OnCheckedChangeListener() {
            @Override
            public void onCheckedChanged(RadioGroup group, int checkedId) {
                boolean senderMode = checkedId == senderRadio.getId();
                senderPanel.setVisibility(senderMode ? View.VISIBLE : View.GONE);
                if (senderMode) {
                    log("发送端模式：填写接收端 IP 后点开始。\n本机 IP: " + localIps());
                } else {
                    log("接收端模式：点开始后会自动装载虚拟相机（需要 root 授权）。\n"
                            + "发送端请连接: " + localIps() + " : 8899");
                }
            }
        });

        startBtn.setOnClickListener(new View.OnClickListener() {
            @Override
            public void onClick(View v) {
                doStart();
            }
        });
        stopBtn.setOnClickListener(new View.OnClickListener() {
            @Override
            public void onClick(View v) {
                doStop();
            }
        });
        return scroll;
    }

    private String localIps() {
        StringBuilder sb = new StringBuilder();
        try {
            Enumeration<NetworkInterface> nis = NetworkInterface.getNetworkInterfaces();
            while (nis.hasMoreElements()) {
                NetworkInterface ni = nis.nextElement();
                if (ni.isLoopback() || !ni.isUp()) {
                    continue;
                }
                Enumeration<InetAddress> addrs = ni.getInetAddresses();
                while (addrs.hasMoreElements()) {
                    InetAddress a = addrs.nextElement();
                    if (a instanceof Inet4Address && a.isSiteLocalAddress()) {
                        if (sb.length() > 0) {
                            sb.append("  ");
                        }
                        sb.append(a.getHostAddress());
                    }
                }
            }
        } catch (Exception ignored) {
        }
        return sb.length() == 0 ? "(无局域网 IP)" : sb.toString();
    }

    private void log(String s) {
        Log.i(TAG, s);
        final String line = s;
        main.post(new Runnable() {
            @Override
            public void run() {
                if (statusView == null) {
                    return;
                }
                statusView.append("\n" + line);
                CharSequence t = statusView.getText();
                if (t.length() > 12000) {
                    statusView.setText(t.subSequence(t.length() - 10000, t.length()));
                }
            }
        });
    }

    private void doStart() {
        if (senderRadio.isChecked()) {
            if (checkSelfPermission("android.permission.CAMERA")
                    != PackageManager.PERMISSION_GRANTED) {
                pendingStart = true;
                requestPermissions(new String[] {"android.permission.CAMERA"}, 42);
                return;
            }
            startSender();
        } else {
            startReceiver();
        }
    }

    private void startSender() {
        String ip = ipEdit.getText().toString().trim();
        if (ip.length() == 0) {
            log("请填写接收端 IP");
            return;
        }
        int port = 8899;
        try {
            port = Integer.parseInt(portEdit.getText().toString().trim());
        } catch (Exception ignored) {
        }
        if (sender != null) {
            sender.stop();
            sender = null;
        }
        log("发送端: 连接 " + ip + ":" + port);
        sender = new Sender(this, ip, port, new Sender.Listener() {
            private long lastFrameLog;

            @Override
            public void onLog(String msg) {
                log(msg);
            }

            @Override
            public void onFrame(int bytes) {
                long now = System.currentTimeMillis();
                if (now - lastFrameLog > 1000) {
                    lastFrameLog = now;
                    log("sent frame, " + bytes + " bytes");
                }
            }
        });
        sender.start();
    }

    private void startReceiver() {
        log("接收端: 开始装载（需要 root 授权）...");
        ReceiverSetup.start(this, new ReceiverSetup.Listener() {
            @Override
            public void onLog(String line) {
                log(line);
            }

            @Override
            public void onDone(boolean ok) {
                if (ok) {
                    log("接收就绪: 发送端请连接 " + localIps() + " : 8899");
                } else {
                    log("接收失败, 请检查 root 授权与日志");
                }
            }
        });
    }

    private void stopReceiver() {
        log("停止接收: 关闭 provider 与 writer ...");
        new Thread(new Runnable() {
            @Override
            public void run() {
                log(Root.run("setprop vendor.camera.extprovider.start 0; "
                        + "stop vendor.camera.provider-ext; pkill -x vcam_writer; echo stopped"));
            }
        }, "receiver-stop").start();
    }

    private void doStop() {
        if (senderRadio.isChecked()) {
            if (sender != null) {
                sender.stop();
                sender = null;
                log("发送端已停止");
            }
        } else {
            stopReceiver();
        }
    }

    @Override
    public void onRequestPermissionsResult(int requestCode, String[] permissions,
            int[] grantResults) {
        super.onRequestPermissionsResult(requestCode, permissions, grantResults);
        if (requestCode == 42) {
            if (grantResults.length > 0 && grantResults[0] == PackageManager.PERMISSION_GRANTED) {
                if (pendingStart) {
                    startSender();
                }
            } else {
                log("CAMERA 权限被拒绝");
            }
            pendingStart = false;
        }
    }

    @Override
    protected void onDestroy() {
        if (sender != null) {
            sender.stop();
            sender = null;
        }
        super.onDestroy();
    }
}
