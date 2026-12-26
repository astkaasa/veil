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

/** Reuse only a confirmed blank WebView, never the previous video document.
 * Only HTTPS manifest addresses and the browser's public user agent leave the view. */
final class StreamResolver extends WebViewClient {
    private final Activity owner;
    private final Handler main = new Handler(Looper.getMainLooper());
    private WebView view, spare;
    private boolean blank;
    private final Handler idle = new Handler(Looper.getMainLooper());
    void releaseSpare(){
        idle.removeCallbacksAndMessages(null);
        if(spare!=null)spare.destroy();
        spare=null;
        blank=false;
    }
    private WebView acquire(){
        if(!blank || spare==null){
            releaseSpare();
            return new WebView(owner);
        }
        idle.removeCallbacksAndMessages(null);
        WebView w=spare;
        spare=null;
        blank=false;
        w.clearHistory();
        return w;
    }
    private void retire(WebView w){
        spare=w;
        w.setWebViewClient(new WebViewClient(){
            @Override public void onPageFinished(WebView v,String url){
                if(v==spare && "about:blank".equals(url) && url.equals(v.getUrl()))blank=true;
            }
            @Override public boolean shouldOverrideUrlLoading(WebView v,WebResourceRequest r){
                return !"about:blank".equals(r.getUrl().toString());
            }
            @Override public boolean onRenderProcessGone(WebView v,RenderProcessGoneDetail d){
                if(v==spare)releaseSpare();
                return true;
            }
        });
        w.stopLoading();
        w.loadUrl("about:blank");
        idle.postDelayed(this::releaseSpare,30000);
    }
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
        finish(null);
        if (Sites.index(url) != 1) { result.success(null); return; }
        page = url;
        reply = result;
        try {
            WebView w = view = acquire();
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
    @Override public void onLoadResource(WebView w,String address){
        // Resource activity is only a wakeup. Only the player snapshot can supply the URL.
        if(w==view && Sites.manifest(address) && Sites.sameVideo(page,w.getUrl()))schedule(w);
    }
    private int probes;
    private void schedule(WebView w){
        if(w!=view || "about:blank".equals(w.getUrl()))return;
        main.removeCallbacks(probe);
        main.post(probe);
    }
    private void inspect(){
        final WebView w=view;
        if(w==null)return;
        if(Sites.challenge(w.getUrl())) { fail("verify"); return; }
        if(!Sites.sameVideo(page,w.getUrl())) { fail("missing"); return; }
        MethodChannel.Result ownerReply=reply;
        sample(w,page,true,src->{
            if(w!=view || ownerReply!=reply)return;
            if("verify".equals(src)){fail("verify");return;}
            if(src!=null && Sites.sameVideo(page,w.getUrl())){
                finish(info(w,src));
                return;
            }
            main.removeCallbacks(probe);
            main.postDelayed(probe,probes++ < 8 ? 100 : probes < 20 ? 250 : 700);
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
    void cancel(){finish(null);releaseSpare();}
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
            if(info!=null && info.containsKey("url") && !owner.isFinishing()){
                try { retire(w); } catch(RuntimeException error){releaseSpare();}
            }else w.destroy();
        }
        if(result!=null)result.success(info);
    }
}
