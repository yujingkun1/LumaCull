package app.lumacull.mobile;

import android.app.Activity;
import android.content.Intent;
import android.graphics.Color;
import android.net.Uri;
import android.os.Build;
import android.os.Bundle;
import android.util.Base64;
import android.view.View;
import android.view.WindowInsets;
import android.webkit.JavascriptInterface;
import android.webkit.ValueCallback;
import android.webkit.WebChromeClient;
import android.webkit.WebResourceRequest;
import android.webkit.WebResourceResponse;
import android.webkit.WebSettings;
import android.webkit.WebView;
import android.webkit.WebViewClient;

import org.json.JSONObject;

import java.io.ByteArrayInputStream;
import java.io.File;
import java.io.FileInputStream;
import java.io.FileOutputStream;
import java.io.IOException;
import java.io.OutputStream;
import java.util.HashMap;
import java.util.LinkedHashSet;
import java.util.Locale;
import java.util.Map;
import java.util.concurrent.ExecutorService;
import java.util.concurrent.Executors;

/** Local WebView with system document pickers. No network or storage permissions. */
public final class MainActivity extends Activity {
    private static final String HOME = "https://appassets.androidplatform.net/";
    private static final int OPEN = 10, SAVE = 11;
    private final ExecutorService writer = Executors.newSingleThreadExecutor();
    private final Bridge bridge = new Bridge();
    private WebView web;
    private ValueCallback<Uri[]> picker;
    private int pending;
    private File outgoing;

    @Override protected void onCreate(Bundle state) {
        super.onCreate(state);
        web = new WebView(this);
        web.setBackgroundColor(Color.rgb(20,21,23));
        if (Build.VERSION.SDK_INT >= 35) {
            web.setOnApplyWindowInsetsListener((view,insets) -> {
                android.graphics.Insets safe = insets.getInsets(WindowInsets.Type.systemBars() |
                        WindowInsets.Type.displayCutout() | WindowInsets.Type.ime());
                view.setPadding(safe.left,safe.top,safe.right,safe.bottom);
                return WindowInsets.CONSUMED;
            });
        }
        setContentView(web);
        WebSettings settings = web.getSettings();
        settings.setJavaScriptEnabled(true);
        settings.setDomStorageEnabled(true);
        settings.setAllowFileAccess(false);
        settings.setMixedContentMode(WebSettings.MIXED_CONTENT_NEVER_ALLOW);
        settings.setMediaPlaybackRequiresUserGesture(false);
        web.setWebViewClient(new LocalSite());
        web.setWebChromeClient(new WebChromeClient() {
            @Override public boolean onShowFileChooser(WebView view, ValueCallback<Uri[]> callback,
                                                        FileChooserParams options) {
                if (picker != null) picker.onReceiveValue(null);
                picker = callback;
                String accepts = String.join(",", options.getAcceptTypes());
                Intent intent = new Intent(Intent.ACTION_OPEN_DOCUMENT)
                        .addCategory(Intent.CATEGORY_OPENABLE).setType("*/*")
                        .putExtra(Intent.EXTRA_ALLOW_MULTIPLE, options.getMode() == FileChooserParams.MODE_OPEN_MULTIPLE);
                if (accepts.contains("image") && accepts.contains("video"))
                    intent.putExtra(Intent.EXTRA_MIME_TYPES,new String[]{"image/*","video/*"});
                try { startActivityForResult(intent,OPEN); }
                catch (RuntimeException e) { picker = null; callback.onReceiveValue(null); }
                return true;
            }
        });
        web.addJavascriptInterface(bridge,"LumaFiles");
        web.loadUrl(HOME+"index.html");
    }

    private static String mime(String path) {
        String name = path.toLowerCase(Locale.ROOT);
        if (name.endsWith(".js")) return "application/javascript";
        if (name.endsWith(".css")) return "text/css";
        if (name.endsWith(".html")) return "text/html";
        if (name.endsWith(".webmanifest")) return "application/manifest+json";
        if (name.endsWith(".png")) return "image/png";
        if (name.endsWith(".jpg") || name.endsWith(".jpeg")) return "image/jpeg";
        if (name.endsWith(".json")) return "application/json";
        if (name.endsWith(".zip")) return "application/zip";
        if (name.endsWith(".csv")) return "text/csv";
        return "text/plain";
    }
    private final class LocalSite extends WebViewClient {
        @Override public boolean shouldOverrideUrlLoading(WebView view, WebResourceRequest request) {
            return !request.getUrl().toString().equals(HOME+"index.html");
        }
        @Override public WebResourceResponse shouldInterceptRequest(WebView view, WebResourceRequest request) {
            String url = request.getUrl().toString();
            if (url.startsWith(HOME) && request.getMethod().equals("GET")) {
                String file = url.substring(HOME.length());
                if (file.matches("(vendor/)?[A-Za-z0-9_][A-Za-z0-9._-]*")) {
                    try {
                        Map<String,String> headers = new HashMap<>();
                        headers.put("Cache-Control","no-store");
                        headers.put("X-Content-Type-Options","nosniff");
                        return new WebResourceResponse(mime(file), "utf-8",200,"OK",headers,getAssets().open(file));
                    } catch (IOException ignored) { /* unknown asset */ }
                }
            }
            return new WebResourceResponse("text/plain","UTF-8",404,"Missing",null,new ByteArrayInputStream(new byte[0]));
        }
    }

    private void reply(int id, boolean success, String error) {
        runOnUiThread(() -> {
            if (web != null) web.evaluateJavascript("window.lumaReply("+id+","+success+","+JSONObject.quote(error)+")",null);
        });
    }

    private final class Bridge {
        private File tmp;
        private String title;
        private FileOutputStream sink;
        synchronized void cancel() {
            if (sink != null) try { sink.close(); } catch (IOException ignored) { }
            if (tmp != null) tmp.delete();
            sink = null; tmp = null; title = null;
        }
        @JavascriptInterface public synchronized void send(int id,String op,String value) {
            try {
                switch (op) {
                    case "begin":
                        cancel();
                        if (value.length()>180 || !value.toLowerCase(Locale.ROOT).matches("[^/\\\\\\p{Cntrl}]+[.](jpg|jpeg|zip|json|csv|txt)"))
                            throw new IOException();
                        tmp = File.createTempFile("export-", ".tmp",getCacheDir());
                        title = value;
                        sink = new FileOutputStream(tmp);
                        break;
                    case "chunk":
                        if (sink == null || value.length()>360000) throw new IOException();
                        sink.write(Base64.decode(value,Base64.NO_WRAP));
                        break;
                    case "finish":
                        if (sink == null) throw new IOException();
                        sink.close(); sink = null;
                        File ready = tmp;
                        String name = title;
                        tmp = null; title = null;
                        runOnUiThread(() -> chooseTarget(id,ready,name));
                        return;
                    case "abort": cancel(); break;
                    default: throw new IOException();
                }
                reply(id,true,"");
            } catch (Exception e) { cancel(); reply(id,false,"暂存失败，请检查可用空间"); }
        }
    }
    private void chooseTarget(int id,File data,String name) {
        if (web == null || outgoing != null) { data.delete(); reply(id,false,"请稍候再保存"); return; }
        outgoing = data;
        pending = id;
        try {
            startActivityForResult(new Intent(Intent.ACTION_CREATE_DOCUMENT).addCategory(Intent.CATEGORY_OPENABLE)
                    .setType(mime(name)).putExtra(Intent.EXTRA_TITLE,name), SAVE);
        } catch (RuntimeException e) {
            outgoing = null; data.delete(); reply(id,false,"找不到系统文件选择器");
        }
    }
    private void accept(LinkedHashSet<Uri> files,Uri uri) {
        if (uri!=null && "content".equals(uri.getScheme())) files.add(uri);
    }
    @Override protected void onActivityResult(int request,int result,Intent data) {
        super.onActivityResult(request,result,data);
        if (request==OPEN && picker!=null) {
            LinkedHashSet<Uri> files = new LinkedHashSet<>();
            if (result==RESULT_OK && data!=null) {
                accept(files,data.getData());
                if (data.getClipData()!=null)
                    for (int i=0;i<data.getClipData().getItemCount();i++)
                        accept(files,data.getClipData().getItemAt(i).getUri());
            }
            picker.onReceiveValue(files.isEmpty() ? null : files.toArray(new Uri[0]));
            picker = null;
        } else if (request==SAVE && outgoing!=null) {
            File input = outgoing;
            outgoing = null;
            int id = pending;
            Uri target = data == null ? null : data.getData();
            if (result!=RESULT_OK || target==null || !"content".equals(target.getScheme())) {
                input.delete(); reply(id,false,""); return;
            }
            writer.execute(() -> {
                String message = "";
                try (FileInputStream from = new FileInputStream(input);
                     OutputStream to = getContentResolver().openOutputStream(target,"wt")) {
                    if (to==null) throw new IOException();
                    byte[] buffer = new byte[131072];
                    int read;
                    while ((read=from.read(buffer))>0) to.write(buffer,0,read);
                } catch (Exception error) { message = "保存失败，请检查空间与文件权限"; }
                finally { input.delete(); }
                reply(id,message.isEmpty(),message);
            });
        }
    }
    @Override public void onBackPressed() {
        if (web == null) { super.onBackPressed(); return; }
        web.evaluateJavascript("window.lumaBack ? !!window.lumaBack() : false",
                didHandle -> { if (!"true".equals(didHandle)) moveTaskToBack(true); });
    }
    @Override protected void onDestroy() {
        if (picker!=null) picker.onReceiveValue(null);
        if (outgoing!=null) outgoing.delete();
        bridge.cancel();
        writer.shutdown();
        web.removeJavascriptInterface("LumaFiles");
        web.destroy(); web = null;
        super.onDestroy();
    }
}
