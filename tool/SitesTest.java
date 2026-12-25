package app.lume.veil;

public class SitesTest {
    public static void main(String[] args) {
        assert Sites.index("https://www.pornhub.com/view_video.php?viewkey=example")==0;
        assert Sites.index("https://missav.ws/abc")==1;
        assert Sites.index("https://missav.ai/")==1;
        assert Sites.index("https://missav.com/")==1;
        for(String url:new String[]{null,"http://missav.ws","https://missav.ws.example","https://fakepornhub.com","https://missav.ws@other.com","javascript:alert(1)","https://user@missav.ws","https://missav.ws:1234"}) assert Sites.index(url)==-1;
        String video="https://missav.ws/dm13/cn/sample-001";
        assert Sites.sameVideo(video,"https://missav.ai/en/sample-001?ref=home");
        assert !Sites.sameVideo(video,"https://missav.ai/en/related-001");
        assert !Sites.sameVideo(video,"https://missav.ai/en/search/sample-001");
        assert !Sites.sameVideo(video,"https://missav.ai.evil.test/cn/sample-001");
        assert Sites.challenge("https://challenges.cloudflare.com");
        assert !Sites.challenge("https://challenges.cloudflare.com.evil.test/");
        assert Sites.manifest("https://stream.surrit.com/id/playlist.m3u8?token=test");
        for(String src:new String[]{"https://surrit.com.fake.org/main.m3u8","https://surrit.com/a/preview.m3u8","https://surrit.com/a/preview.mp4","http://surrit.com/movie.m3u8","https://foo@surrit.com/movie.m3u8","https://surrit.com/ads/main.m3u8"}) assert !Sites.manifest(src);
        assert Sites.media("https://a.phncdn.com/clip");
        assert Sites.media("https://surrit.com/video.ts");
        assert !Sites.media("https://surrit.com.invalid/clip");
        assert !Sites.media("http://surrit.com/clip");
        assert !Sites.media("https://user@surrit.com/clip");
        assert Sites.ad("a.exoclick.com");
        assert !Sites.ad("notexoclick.com");
    }
}
