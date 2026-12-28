package app.lume.veil;

import android.app.Dialog;
import android.content.*;
import android.net.Uri;
import android.os.Build;
import android.os.Handler;
import android.os.Looper;
import androidx.lifecycle.Lifecycle;
import android.provider.Settings;
import android.view.View;
import android.view.WindowManager;
import android.webkit.*;
import android.widget.Button;
import android.widget.LinearLayout;
import java.util.HashMap;
import java.util.Map;
import io.flutter.embedding.android.FlutterActivity;
import io.flutter.embedding.engine.FlutterEngine;
import io.flutter.plugin.common.*;

public class MainActivity extends FlutterActivity {
    private MethodChannel channel;
    private SharedPreferences prefs;
    private Dialog session;
    private final StreamResolver streams = new StreamResolver(this);
    private String incoming(Intent intent) {
        String url = intent.getDataString();
        return Intent.ACTION_VIEW.equals(intent.getAction()) && Sites.index(url)>=0 ? url : null;
    }

    @Override public void configureFlutterEngine(FlutterEngine engine) {
        super.configureFlutterEngine(engine);
        prefs=getSharedPreferences("settings",MODE_PRIVATE);
        channel=new MethodChannel(engine.getDartExecutor().getBinaryMessenger(),"veil/browser");
        channel.setMethodCallHandler(this::command);
    }

    @Override protected void onNewIntent(Intent intent) {
        super.onNewIntent(intent);
        String url=incoming(intent);
        if(url==null)return;
        if(session!=null) session.dismiss();
        streams.cancel();
        setIntent(intent);
        channel.invokeMethod("incoming",url);
    }

    private MethodChannel.Result fileResult,authResult;
    private String exportText;
    private boolean secure, autoPip;
    private static final int IMPORT=4201,EXPORT=4202,PIN=4203;
    private void privacy(boolean enabled){
        secure=enabled;
        if(enabled)getWindow().addFlags(WindowManager.LayoutParams.FLAG_SECURE);
        else getWindow().clearFlags(WindowManager.LayoutParams.FLAG_SECURE);
    }
    private void finishAuth(boolean ok){
        MethodChannel.Result pending=authResult;
        authResult=null;
        if(pending!=null)pending.success(ok);
    }
    private void credential(){
        android.app.KeyguardManager km=(android.app.KeyguardManager)getSystemService(KEYGUARD_SERVICE);
        Intent i=km.createConfirmDeviceCredentialIntent("Veil","验证设备锁屏凭据");
        if(i==null){finishAuth(false);return;}
        try{startActivityForResult(i,PIN);}catch(RuntimeException e){finishAuth(false);}
    }
    private void authenticate(MethodChannel.Result result){
        if(authResult!=null){result.success(false);return;}
        authResult=result;
        if(Build.VERSION.SDK_INT<28){credential();return;}
        try{
            android.hardware.biometrics.BiometricPrompt.Builder b=
                new android.hardware.biometrics.BiometricPrompt.Builder(this).setTitle("解锁 Veil");
            if(Build.VERSION.SDK_INT>=29)b.setDeviceCredentialAllowed(true);
            else b.setNegativeButton("使用锁屏密码",getMainExecutor(),(d,n)->credential());
            b.build().authenticate(new android.os.CancellationSignal(),getMainExecutor(),
                new android.hardware.biometrics.BiometricPrompt.AuthenticationCallback(){
                    @Override public void onAuthenticationSucceeded(android.hardware.biometrics.BiometricPrompt.AuthenticationResult r){finishAuth(true);}
                    @Override public void onAuthenticationError(int code,CharSequence msg){
                        if(Build.VERSION.SDK_INT==28 && code!=5 && code!=10 && code!=13)credential();
                        else if(code!=13)finishAuth(false);
                    }
                });
        }catch(RuntimeException e){credential();}
    }

    private void document(String text,MethodChannel.Result result){
        if(fileResult!=null){result.error("busy","文件选择器已打开",null);return;}
        Intent i=new Intent(text==null?Intent.ACTION_OPEN_DOCUMENT:Intent.ACTION_CREATE_DOCUMENT);
        i.addCategory(Intent.CATEGORY_OPENABLE);
        i.setType(text==null?"*/*":"application/json");
        if(text!=null)i.putExtra(Intent.EXTRA_TITLE,"Veil-bookmarks.json");
        fileResult=result;
        exportText=text;
        try{startActivityForResult(i,text==null?IMPORT:EXPORT);}
        catch(RuntimeException e){fileResult=null;exportText=null;result.error("io","无法打开文件选择器",null);}
    }
    @Override protected void onActivityResult(int request,int status,Intent data){
        if(request==PIN){finishAuth(status==RESULT_OK);return;}
        if((request!=IMPORT && request!=EXPORT)||fileResult==null){super.onActivityResult(request,status,data);return;}
        MethodChannel.Result out=fileResult;
        String text=exportText;
        fileResult=null;exportText=null;
        Uri uri=data==null?null:data.getData();
        if(status!=RESULT_OK||uri==null||!"content".equals(uri.getScheme())){out.success(null);return;}
        new Thread(()->{
            try{
                if(request==EXPORT){
                    try(java.io.OutputStream stream=getContentResolver().openOutputStream(uri,"wt")){
                        stream.write(text.getBytes(java.nio.charset.StandardCharsets.UTF_8));
                    }
                    runOnUiThread(()->out.success("ok"));
                }else{
                    try(java.io.InputStream stream=getContentResolver().openInputStream(uri)){
                        java.io.ByteArrayOutputStream bytes=new java.io.ByteArrayOutputStream();
                        byte[] block=new byte[8192];int n;
                        while((n=stream.read(block))!=-1){
                            if(bytes.size()+n>4*1024*1024)throw new java.io.IOException();
                            bytes.write(block,0,n);
                        }
                        String contents=bytes.toString("UTF-8");
                        runOnUiThread(()->out.success(contents));
                    }
                }
            }catch(Exception ex){runOnUiThread(()->out.error("io","文件读写失败或超过 4 MB",null));}
        }).start();
    }
    private final Handler mainHandler = new Handler(Looper.getMainLooper());
    private final PipExit pipExit = new PipExit(new PipExit.Host() {
        @Override public PipExit.State snapshot() {
            Lifecycle.State state = getLifecycle().getCurrentState();
            if (isChangingConfigurations()) return PipExit.State.TRANSITION;
            if (isFinishing() || !state.isAtLeast(Lifecycle.State.STARTED))
                return PipExit.State.STOPPED;
            if (Build.VERSION.SDK_INT >= 26 && isInPictureInPictureMode())
                return PipExit.State.VISIBLE;
            return state == Lifecycle.State.RESUMED
                ? PipExit.State.RESUMED : PipExit.State.TRANSITION;
        }

        @Override public void publish(PipExit.State state) {
            if (channel != null) channel.invokeMethod("pipState", state.name());
        }

        @Override public void schedule(Runnable check, long delayMs) {
            mainHandler.postDelayed(check, delayMs);
        }

        @Override public void cancel(Runnable check) {
            mainHandler.removeCallbacks(check);
        }
    });

    @Override protected void onResume() {
        super.onResume();
        pipExit.resumed();
    }

    private boolean pip(){
        if(Build.VERSION.SDK_INT<26 || session!=null || !getPackageManager().hasSystemFeature("android.software.picture_in_picture"))return false;
        try {
            boolean entered = enterPictureInPictureMode(new android.app.PictureInPictureParams.Builder()
                .setAspectRatio(new android.util.Rational(16,9)).build());
            if (entered) pipExit.modeChanged(true);
            return entered;
        } catch (RuntimeException e) {
            return false;
        }
    }
    @Override public void onUserLeaveHint(){
        super.onUserLeaveHint();
        if(autoPip)pip();
    }
    @Override public void onPictureInPictureModeChanged(boolean enabled,android.content.res.Configuration config){
        super.onPictureInPictureModeChanged(enabled,config);
        pipExit.modeChanged(enabled);
    }
    private double level(boolean light,double delta){
        if(light){
            WindowManager.LayoutParams p=getWindow().getAttributes();
            float v=p.screenBrightness;
            if(v<0)v=Settings.System.getInt(getContentResolver(),Settings.System.SCREEN_BRIGHTNESS,128)/255f;
            p.screenBrightness=delta==99?-1f:(float)Math.max(.02,Math.min(1,v+delta));
            getWindow().setAttributes(p);
            return p.screenBrightness;
        }
        android.media.AudioManager a=(android.media.AudioManager)getSystemService(AUDIO_SERVICE);
        int max=Math.max(1,a.getStreamMaxVolume(3));
        int v=Math.max(0,Math.min(max,a.getStreamVolume(3)+(int)Math.round(delta*max)));
        if(delta!=0)a.setStreamVolume(3,v,0);
        return v/(double)max;
    }
    private final java.util.concurrent.ExecutorService writes =
        java.util.concurrent.Executors.newSingleThreadExecutor();
    private boolean writeFailed;
    private void save(SharedPreferences.Editor editor) {
        // Serialize disk writes off the UI thread and report failures once.
        writes.execute(()->{
            boolean ok;
            try { ok=editor.commit(); } catch(RuntimeException e){ok=false;}
            if(!ok && !writeFailed) runOnUiThread(()->{
                if(!isDestroyed()) android.widget.Toast.makeText(this,
                    "设置保存失败，请检查存储空间",android.widget.Toast.LENGTH_LONG).show();
            });
            writeFailed=!ok;
        });
    }

    private boolean clearing;
    private void clearSites(MethodChannel.Result result){
        if(clearing || session!=null){result.error("busy","请先关闭站点窗口",null);return;}
        streams.cancel();
        clearing=true;
        try {
            CookieManager manager=CookieManager.getInstance();
            manager.removeAllCookies(ignored->{
                try {
                    manager.flush();
                    WebStorage.getInstance().deleteAllData();
                    WebViewDatabase.getInstance(this).clearHttpAuthUsernamePassword();
                    result.success(null);
                } catch (RuntimeException ex){result.error("storage","站点数据清除失败",null);}
                finally {clearing=false;}
            });
        } catch(RuntimeException e){clearing=false;result.error("engine","WebView 不可用",null);}
    }

    private void command(MethodCall call,MethodChannel.Result result) {
        String url=call.arguments instanceof String?(String)call.arguments:null;
        switch(call.method){
            case "init":
                streams.setSnapshot(url);
                Map<String,Object> data=new HashMap<>();
                Map<String,?> stored=prefs.getAll();
                for(String k:new String[]{"prefs","watched","queries","bookmarks","history","quality0","quality1"}){
                    Object value=stored.get(k);
                    if(value instanceof String)data.put(k,value);
                }
                for(String k:new String[]{"columns","site"}){
                    Object value=stored.get(k);
                    if(value instanceof Integer)data.put(k,value);
                }
                if(stored.get("preview") instanceof Boolean)data.put("preview",stored.get("preview"));
                privacy(Boolean.TRUE.equals(stored.get("secure")));
                data.put("url",incoming(getIntent()));
                data.put("cacheDir",getCacheDir().getAbsolutePath());
                result.success(data);
                return;
            case "mediaCookies":
                if(clearing || !Sites.media(url)){result.success(null);return;}
                try {result.success(CookieManager.getInstance().getCookie(url));}
                catch(RuntimeException unavailable){result.error("cookie_lookup", "Cookie store unavailable", null);}
                return;
            case "clearSites":clearSites(result);return;
            case "prefs":case "watched":case "queries":save(prefs.edit().putString(call.method,url));break;
            case "secure":privacy((Boolean)call.arguments);save(prefs.edit().putBoolean("secure",secure));break;
            case "unlock":authenticate(result);return;
            case "export":case "import":document(url,result);return;
            case "brightness":case "volume":
                try{result.success(level("brightness".equals(call.method),((Number)call.arguments).doubleValue()));}
                catch(RuntimeException e){result.success(0.0);}return;
            case "screenOn":
                if (Boolean.TRUE.equals(call.arguments)) {
                    getWindow().addFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON);
                } else {
                    getWindow().clearFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON);
                }
                break;
            case "pip":result.success(pip());return;
            case "autoPip":autoPip=(Boolean)call.arguments;break;
            case "quality0": case "quality1":
                save(prefs.edit().putString(call.method,url)); break;
            case "columns": save(prefs.edit().putInt("columns",(Integer)call.arguments)); break;
            case "store": save(prefs.edit().putString("bookmarks",url)); break;
            case "history": save(prefs.edit().putString("history",url)); break;
            case "site": save(prefs.edit().putInt("site",(Integer)call.arguments)); break;
            case "preview": save(prefs.edit().putBoolean("preview",(Boolean)call.arguments)); break;
            case "links":
                String action=Build.VERSION.SDK_INT>=31 ? Settings.ACTION_APP_OPEN_BY_DEFAULT_SETTINGS : Settings.ACTION_APPLICATION_DETAILS_SETTINGS;
                try {startActivity(new Intent(action,Uri.parse("package:"+getPackageName())));}
                catch(ActivityNotFoundException e){startActivity(new Intent(Settings.ACTION_APPLICATION_DETAILS_SETTINGS,Uri.parse("package:"+getPackageName())));}
                break;
            default:
                if(Sites.index(url)<0){result.error("domain","Unsupported URL",null);return;}
                switch(call.method){
                    case "resolve":
                        if(clearing || session!=null)result.success(null);
                        else streams.start(url,result);
                        return;
                    case "cancelResolve": streams.cancelPage(url); result.success(null); return;
                    case "cookies": result.success(CookieManager.getInstance().getCookie(url));return;
                    case "session": openSite(url,result,false);return;
                    case "sitePlayer": openSite(url,result,true);return;
                    case "browser":
                        Intent open=new Intent(Intent.ACTION_VIEW,Uri.parse(url));
                        startActivity(Intent.createChooser(open,"选择浏览器")
                            .putExtra(Intent.EXTRA_EXCLUDE_COMPONENTS,new ComponentName[]{getComponentName()}));
                        break;
                    default:result.notImplemented();return;
                }
        }
        result.success(null);
    }

    // Only opened explicitly for verification or playback requiring site scripts.
    private void openSite(String url,MethodChannel.Result result,boolean player) {
        streams.cancel();
        if(session!=null || clearing){result.success(player?null:false);return;}
        final WebView view;
        try { view=new WebView(this); }
        catch(RuntimeException e){result.error("engine","Android WebView 不可用",null);return;}
        Dialog dialog=new Dialog(this,android.R.style.Theme_Material_Light_NoActionBar);
        session=dialog;
        if(secure)dialog.getWindow().addFlags(WindowManager.LayoutParams.FLAG_SECURE);
        LinearLayout layout=new LinearLayout(this);
        layout.setOrientation(LinearLayout.VERTICAL);
        Button done=new Button(this);
        done.setText(player?"关闭站点播放器":"完成验证或登录，返回应用");
        LinearLayout bar=new LinearLayout(this);
        bar.addView(done,new LinearLayout.LayoutParams(0,-2,1));
        final boolean[] gone={false};
        final int[] navigation={0};
        final android.os.Handler handler=new android.os.Handler(getMainLooper());
        final String[] selected={null};
        final boolean transfer=player && Sites.index(url)==1;
        Button nativeButton=new Button(this);
        Button reload=new Button(this);
        reload.setText("重新加载");
        reload.setVisibility(View.GONE);
        reload.setOnClickListener(v->{ if(!gone[0])view.loadUrl(url); });
        final Runnable inspect=new Runnable(){
            @Override public void run(){
                if(session!=dialog || gone[0] || !Sites.sameVideo(url,view.getUrl()))return;
                int ticket=navigation[0];
                streams.sample(view,url,false,src->{
                    if(session!=dialog || gone[0] || ticket!=navigation[0])return;
                    if(src!=null && !"verify".equals(src) && Sites.sameVideo(url,view.getUrl())){
                        nativeButton.setEnabled(true);
                        nativeButton.setText("切换原生播放");
                    } else {
                        handler.postDelayed(this,1200);
                    }
                });
            }
        };
        if(transfer){
            nativeButton.setText("请先播放视频");
            nativeButton.setEnabled(false);
            nativeButton.setOnClickListener(v->{
                int ticket=navigation[0];
                nativeButton.setEnabled(false);
                streams.sample(view,url,false,src->{
                    if(session!=dialog || gone[0] || ticket!=navigation[0])return;
                    if(src!=null && !"verify".equals(src) && Sites.sameVideo(url,view.getUrl())){
                        selected[0]=src;
                        dialog.dismiss();
                    } else {
                        nativeButton.setText("未检测到正片源");
                        handler.postDelayed(inspect,1000);
                    }
                });
            });
            bar.addView(nativeButton,new LinearLayout.LayoutParams(0,-2,1));
        }
        bar.addView(reload);
        layout.addView(bar);
        layout.addView(view,new LinearLayout.LayoutParams(-1,0,1));
        view.getSettings().setJavaScriptEnabled(true);
        view.getSettings().setDomStorageEnabled(true);
        view.getSettings().setAllowFileAccess(false);
        view.getSettings().setAllowContentAccess(false);
        view.getSettings().setSupportMultipleWindows(true);
        view.getSettings().setMixedContentMode(WebSettings.MIXED_CONTENT_NEVER_ALLOW);
        WebChromeClient[] chrome={null};
        if(player){
            dialog.getWindow().addFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON);
            view.setWebChromeClient(chrome[0]=new WebChromeClient(){
                private Dialog fullscreen;
                @Override public void onShowCustomView(View content,CustomViewCallback callback){
                    if(fullscreen!=null){callback.onCustomViewHidden();return;}
                    fullscreen=new Dialog(MainActivity.this,android.R.style.Theme_Black_NoTitleBar_Fullscreen);
                    if(secure)fullscreen.getWindow().addFlags(WindowManager.LayoutParams.FLAG_SECURE);
                    fullscreen.setContentView(content);
                    fullscreen.getWindow().addFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON);
                    fullscreen.setOnDismissListener(d->{fullscreen=null;callback.onCustomViewHidden();});
                    fullscreen.show();
                }
                @Override public void onHideCustomView(){
                    if(fullscreen!=null)fullscreen.dismiss();
                }
            });
        }
        view.setWebViewClient(new WebViewClient(){
            @Override public void onPageStarted(WebView w,String address,android.graphics.Bitmap icon){
                navigation[0]++;
                handler.removeCallbacksAndMessages(null);
                reload.setVisibility(View.GONE);
                handler.postDelayed(()->reload.setVisibility(View.VISIBLE),20000);
                if(transfer){
                    nativeButton.setEnabled(false);
                    nativeButton.setText("请先播放视频");
                }
            }
            @Override public void onPageFinished(WebView w,String address){
                handler.removeCallbacksAndMessages(null);
                if(transfer)handler.post(inspect);
                if(player && Sites.index(address)==Sites.index(url)){
                    w.evaluateJavascript("(function(){let n=0;function center(){const p=document.querySelector('video.player,video#video')||document.querySelector('#player,#playerContainer,main video:not(.preview)');if(p && p.clientHeight){(p.closest('.plyr')||p).scrollIntoView({block:'center'});}else if(++n<16){setTimeout(center,250);}}center();})()",null);
                }
            }
            @Override public boolean shouldOverrideUrlLoading(WebView w,WebResourceRequest r){
                return r.isForMainFrame() && Sites.index(r.getUrl().toString())!=Sites.index(url) && !Sites.challenge(r.getUrl().toString());
            }
            @Override public WebResourceResponse shouldInterceptRequest(WebView w,WebResourceRequest r){
                if(Sites.ad(r.getUrl().getHost()))return new WebResourceResponse("text/plain","UTF-8",null);
                return null;
            }
            @Override public void onReceivedError(WebView w,WebResourceRequest r,WebResourceError e){
                if(r.isForMainFrame() && session==dialog)reload.setVisibility(View.VISIBLE);
            }
            @Override public boolean onRenderProcessGone(WebView w,RenderProcessGoneDetail detail){
                gone[0]=true;
                if(session==dialog)dialog.dismiss();
                return true;
            }
        });
        dialog.setContentView(layout);
        done.setOnClickListener(v->{done.setSelected(true);dialog.dismiss();});
        dialog.setOnDismissListener(d->{
            handler.removeCallbacksAndMessages(null);
            navigation[0]++;
            if(!gone[0])writes.execute(()->CookieManager.getInstance().flush());
            if(chrome[0]!=null)chrome[0].onHideCustomView();
            Map<String,String> media=selected[0]==null?null:StreamResolver.info(view,selected[0]);
            if(!gone[0])view.stopLoading();
            layout.removeView(view);
            view.destroy();
            session=null;
            if(gone[0])result.error("engine","站点窗口已关闭，请重试",null);
            else result.success(player?media:done.isSelected());
        });
        dialog.show();
        view.loadUrl(url);
    }
    @Override protected void onStop(){
        streams.releaseSpare();
        super.onStop();
        // A stopped activity no longer owns a visible PiP surface.
        if(!isChangingConfigurations()) pipExit.stopped();
        if(secure && session!=null && !isChangingConfigurations())session.dismiss();
    }
    @Override protected void onDestroy(){
        pipExit.dispose();
        streams.cancel();
        if(session!=null)session.dismiss();
        writes.shutdown();
        super.onDestroy();
    }
}
