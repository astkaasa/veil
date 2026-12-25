package app.lume.veil;

import java.net.URI;
import java.util.Locale;

final class Sites {
    private static final String[] ADS = {"trafficjunky.net","trafficjunky.com","exoclick.com",
        "exosrv.com","juicyads.com","popads.net","doubleclick.net","adsterra.com","ero-advertising.com"};

    static boolean media(String url) {
        if (index(url) >= 0) return true;
        try {
            URI uri = URI.create(url);
            String h = uri.getHost();
            if (!"https".equalsIgnoreCase(uri.getScheme()) || h == null ||
                uri.getUserInfo() != null || (uri.getPort() != -1 && uri.getPort() != 443)) return false;
            h = h.toLowerCase(Locale.ROOT);
            return h.equals("phncdn.com") || h.endsWith(".phncdn.com")
                || h.equals("surrit.com") || h.endsWith(".surrit.com");
        } catch (RuntimeException invalid) { return false; }
    }

    static int index(String url) {
        if (url == null) return -1;
        try {
            URI uri = URI.create(url);
            if (!"https".equalsIgnoreCase(uri.getScheme()) || uri.getUserInfo()!=null ||
                uri.getHost()==null || (uri.getPort()!=-1 && uri.getPort()!=443)) return -1;
            String host = uri.getHost().toLowerCase(Locale.ROOT);
            if (matches(host,"pornhub.com")) return 0;
            if (matches(host,"missav.ws") || matches(host,"missav.com") || matches(host,"missav.ai")) return 1;
        } catch (IllegalArgumentException ignored) {}
        return -1;
    }

    static boolean manifest(String address) {
        try {
            URI u = URI.create(address);
            if (!"https".equalsIgnoreCase(u.getScheme()) || u.getHost()==null ||
                u.getUserInfo()!=null || (u.getPort()!=-1 && u.getPort()!=443)) return false;
            String path=u.getPath().toLowerCase(Locale.ROOT);
            String host=u.getHost().toLowerCase(Locale.ROOT);
            return (matches(host,"surrit.com") || index(address)==1) &&
                path.endsWith(".m3u8") && !path.contains("preview") && !path.contains("trailer") &&
                !path.contains("/ads/");
        } catch(IllegalArgumentException ignored) {return false;}
    }

    static boolean sameVideo(String original, String current) {
        if (index(original)!=1 || index(current)!=1) return false;
        String id=contentPath(original);
        return !id.isEmpty() && id.equals(contentPath(current));
    }

    private static String contentPath(String url) {
        return URI.create(url).getRawPath().replaceFirst("^/(dm[0-9]+/)?", "")
            .replaceFirst("(?i)^(cn|en|ja|jp|ko|zh|tw|vi|th|id|ms|de|fr|es|pt|ru|it)(-[a-z]+)?/", "")
            .replaceFirst("/+$", "");
    }

    static boolean challenge(String address) {
        if (address==null) return false;
        try {
            URI uri=URI.create(address);
            return "https".equalsIgnoreCase(uri.getScheme()) && uri.getUserInfo()==null &&
                (uri.getPort()==-1 || uri.getPort()==443) &&
                "challenges.cloudflare.com".equalsIgnoreCase(uri.getHost());
        } catch (IllegalArgumentException e) { return false; }
    }

    static boolean ad(String host) {
        if(host!=null) for(String domain:ADS) if(matches(host.toLowerCase(Locale.ROOT), domain)) return true;
        return false;
    }

    private static boolean matches(String host, String domain) {
        return host.equals(domain) || host.endsWith("."+domain);
    }
}
