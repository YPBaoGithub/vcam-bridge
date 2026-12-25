package com.vcam.bridge;

import java.io.BufferedReader;
import java.io.InputStreamReader;

public class Root {
    public static String run(String script) {
        try {
            Process p = new ProcessBuilder("su", "-M", "-c", script)
                    .redirectErrorStream(true).start();
            BufferedReader r = new BufferedReader(new InputStreamReader(p.getInputStream()));
            StringBuilder sb = new StringBuilder();
            String line;
            while ((line = r.readLine()) != null) {
                sb.append(line).append('\n');
            }
            int rc = p.waitFor();
            return sb.toString().trim() + " (rc=" + rc + ")";
        } catch (Exception e) {
            return "root command failed: " + e;
        }
    }
}
