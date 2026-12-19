package app.lumacull.mobile;

import android.view.ViewGroup;
import android.webkit.WebView;
import java.util.concurrent.ArrayBlockingQueue;
import java.util.concurrent.TimeUnit;
import androidx.test.core.app.ActivityScenario;
import androidx.test.ext.junit.runners.AndroidJUnit4;
import org.junit.Test;
import org.junit.runner.RunWith;
import static org.junit.Assert.*;

@RunWith(AndroidJUnit4.class)
public class BridgeTest {
    private String js(ActivityScenario<MainActivity> app, String script) throws Exception {
        ArrayBlockingQueue<String> result = new ArrayBlockingQueue<>(1);
        app.onActivity(activity -> {
            ViewGroup root = activity.findViewById(android.R.id.content);
            WebView browser = (WebView)root.getChildAt(0);
            browser.evaluateJavascript(script, result::offer);
        });
        return result.poll(10,TimeUnit.SECONDS);
    }
    @Test public void offlineUiAndStaging() throws Exception {
        try (ActivityScenario<MainActivity> app = ActivityScenario.launch(MainActivity.class)) {
            String ready = "false";
            for(int i=0;i<60;i++) {
                ready = js(app,"!!(window.lumaNative === 'android' && window.LUMA_LOOKS.length === 16 && document.querySelector('#nav').childElementCount && document.querySelector('#homeHead').childElementCount)");
                if ("true".equals(ready)) break;
                Thread.sleep(500);
            }
            assertEquals("true",ready);
            js(app, "window.lumaReply=(key,ok,error)=>{if(!ok){window.result=error;return;}"+
                "if(key==1)LumaFiles.send(2,'chunk','THVtYQ==');"+
                "if(key==2)LumaFiles.send(3,'abort','');if(key==3)window.result='ok'};"+
                "LumaFiles.send(1,'begin','样片.jpg');");
            String status = "";
            for(int i=0;i<60;i++){
                status = js(app,"window.result");
                if (status != null && !status.equals("null")) break;
                Thread.sleep(250);
            }
            assertEquals("\"ok\"",status);
        }
    }
}
