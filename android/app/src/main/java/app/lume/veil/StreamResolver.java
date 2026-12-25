package app.lume.veil;

import android.app.Activity;
import android.os.Handler;
import android.os.Looper;
import android.view.View;
import android.view.ViewGroup;
import android.webkit.*;
import java.util.*;
import org.json.JSONObject;
import org.json.JSONTokener;
import org.json.JSONException;
import io.flutter.plugin.common.MethodChannel;

/** One short-lived WebView per detail page, shared session with manual verification.
 * Only HTTPS manifest addresses and the browser's public user agent leave the view. */
final class StreamResolver extends WebViewClient {
    private final Activity owner;
    private final Handler main = new Handler(Looper.getMainLooper());
    private WebView view;
    private MethodChannel.Result reply;
    private String page;
    private String snapshot="null";
    private final Runnable timeout = () -> fail("timeout");
    void setSnapshot(String script) {
        if (script!=null && !script.isEmpty()) snapshot=script;
    }

    // The application supplies the same player-bound script on all platforms.
    // Android encodes JS strings once more than WKWebView.
    void sample(WebView w, String expected, boolean center, android.webkit.ValueCallback<String> reply) {
        String js=center ? "window.__veilCenterPlayer=true;"+snapshot : snapshot;
        w.evaluateJavascript(js,raw->{
            String stream=null;
            try {
                Object value=new JSONTokener(raw==null?"null":raw).nextValue();
                if (value instanceof String) {
                    JSONObject data=new JSONObject((String)value);
                    String src=data.optString("stream");
                    if ("verify".equals(data.optString("error"))) stream="verify";
                    else if (Sites.sameVideo(expected,data.optString("page")) && Sites.manifest(src))
                        stream=src;
                }
            } catch (JSONException ignored) { }
            reply.onReceiveValue(stream);
        });
    }

    private final Runnable probe = this::inspect;
    StreamResolver(Activity owner) { this.owner = owner; }

    static Map<String,String> info(WebView w,String src) {
        Map<String,String> info = new HashMap<>();
        info.put("url",src);
        info.put("agent",w.getSettings().getUserAgentString());
        return info;
    }

    void start(String url, MethodChannel.Result result) {
        cancel();
        if (Sites.index(url) != 1) { result.success(null); return; }
        page = url;
        reply = result;
        try {
            WebView w = view = new WebView(owner);
            WebSettings settings = w.getSettings();
            settings.setAllowFileAccess(false);
            settings.setAllowContentAccess(false);
            settings.setMixedContentMode(WebSettings.MIXED_CONTENT_NEVER_ALLOW);
            settings.setJavaScriptEnabled(true);
            settings.setDomStorageEnabled(true);
            settings.setSupportMultipleWindows(true);
            settings.setMediaPlaybackRequiresUserGesture(true);
            w.setImportantForAccessibility(View.IMPORTANT_FOR_ACCESSIBILITY_NO_HIDE_DESCENDANTS);
            w.setFocusable(false);
            w.setClickable(false);
            w.setWebViewClient(this);
            // Keep a normal mobile viewport behind Flutter for lazy player layout.
            ViewGroup root=owner.findViewById(android.R.id.content);
            root.addView(w,0,new ViewGroup.LayoutParams(-1,-1));
            probes=0;
            main.postDelayed(timeout,25000);
            w.loadUrl(url);
        } catch (RuntimeException ex) { fail("engine"); }
    }

    @Override public boolean shouldOverrideUrlLoading(WebView w,WebResourceRequest r) {
        return r.isForMainFrame() && Sites.index(r.getUrl().toString()) != 1 && !Sites.challenge(r.getUrl().toString());
    }
    @Override public WebResourceResponse shouldInterceptRequest(WebView w,WebResourceRequest r) {
        if(Sites.ad(r.getUrl().getHost())) return new WebResourceResponse("text/plain","UTF-8",null);
        return null;
    }
    @Override public void onPageCommitVisible(WebView w,String url){ schedule(w); }
    @Override public void onPageFinished(WebView w,String url){ schedule(w); }
    private int probes;
    private void schedule(WebView w){
        if(w!=view)return;
        main.removeCallbacks(probe);
        main.post(probe);
    }
    private void inspect(){
        final WebView w=view;
        if(w==null)return;
        if(Sites.challenge(w.getUrl())) { fail("verify"); return; }
        if(!Sites.sameVideo(page,w.getUrl())) { fail("missing"); return; }
        sample(w,page,true,src->{
            if(w!=view)return;
            if("verify".equals(src)){fail("verify");return;}
            if(src!=null && Sites.sameVideo(page,w.getUrl())){
                finish(info(w,src));
                return;
            }
            main.removeCallbacks(probe);
            main.postDelayed(probe,probes++ < 5 ? 180 : 750);
        });
    }
    @Override public void onReceivedError(WebView w,WebResourceRequest r,WebResourceError e) {
        if(w==view && r.isForMainFrame())main.post(()->{if(w==view)fail("network");});
    }
    @Override public boolean onRenderProcessGone(WebView w,RenderProcessGoneDetail d){
        if(w==view)fail("engine");
        return true;
    }
    void cancelPage(String address){if(address!=null && address.equals(page))cancel();}
    void cancel(){finish(null);}
    private void fail(String code){finish(Collections.singletonMap("error",code));}
    private void finish(Map<String,String> info) {
        main.removeCallbacksAndMessages(null);
        WebView w=view;
        view=null;
        page=null;
        MethodChannel.Result result=reply;
        reply=null;
        if(w!=null){
            if(w.getParent() instanceof ViewGroup)((ViewGroup)w.getParent()).removeView(w);
            w.destroy();
        }
        if(result!=null)result.success(info);
    }
}
