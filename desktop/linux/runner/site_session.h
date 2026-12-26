#pragma once
#include <flutter_linux/flutter_linux.h>
#include <webkit2/webkit2.h>

// The Dart reader serializes loads. Use the same default WebKit context as
// the visible sign-in window. Never copy the cookie store into Dart.
static WebKitWebView* page = nullptr;
static int page_site = -1;
static WebKitWebView* visible = nullptr;
static GtkWidget* site_window = nullptr;
static int visible_site = -1;

static void site_closed(GtkWidget*, gpointer data) {
  g_autoptr(FlMethodCall) call = FL_METHOD_CALL(data);
  visible = nullptr;
  site_window = nullptr;
  visible_site = -1;
  fl_method_call_respond_success(call, nullptr, nullptr);
}

static gboolean reject_permission(WebKitWebView*, WebKitPermissionRequest* request, gpointer) {
  webkit_permission_request_deny(request);
  return TRUE;
}

static void cleared(GObject* source, GAsyncResult* result, gpointer data) {
  g_autoptr(FlMethodCall) call = FL_METHOD_CALL(data);
  if (webkit_website_data_manager_clear_finish(WEBKIT_WEBSITE_DATA_MANAGER(source), result, nullptr))
    fl_method_call_respond_success(call, nullptr, nullptr);
  else
    fl_method_call_respond_error(call, "storage", "Could not clear WebKit data", nullptr, nullptr);
}

static int site_for_uri(const char* raw) {
  if (!raw) return -1;
  g_autoptr(GUri) uri = g_uri_parse(raw, G_URI_FLAGS_NONE, nullptr);
  if (!uri || g_strcmp0(g_uri_get_scheme(uri), "https") ||
      g_uri_get_userinfo(uri) || !g_uri_get_host(uri) ||
      (g_uri_get_port(uri) != -1 && g_uri_get_port(uri) != 443)) return -1;
  g_autofree gchar* host = g_ascii_strdown(g_uri_get_host(uri), -1);
  g_autofree gchar* name = g_strconcat(".", host, nullptr);
  if (g_str_has_suffix(name, ".pornhub.com")) return 0;
  return g_str_has_suffix(name, ".missav.ws") ||
         g_str_has_suffix(name, ".missav.ai") ||
         g_str_has_suffix(name, ".missav.com") ? 1 : -1;
}

static bool challenge_uri(const char* url) {
  if (!url) return false;
  g_autoptr(GUri) uri = g_uri_parse(url, G_URI_FLAGS_NONE, nullptr);
  return uri && !g_strcmp0(g_uri_get_scheme(uri), "https") && !g_uri_get_userinfo(uri) &&
         (g_uri_get_port(uri) == -1 || g_uri_get_port(uri) == 443) &&
         g_uri_get_host(uri) && !g_ascii_strcasecmp(g_uri_get_host(uri), "challenges.cloudflare.com");
}

static gboolean page_policy(WebKitWebView* view, WebKitPolicyDecision* decision,
                            WebKitPolicyDecisionType type, gpointer) {
  if (type == WEBKIT_POLICY_DECISION_TYPE_RESPONSE) return FALSE;
  auto* action = webkit_navigation_policy_decision_get_navigation_action(
      WEBKIT_NAVIGATION_POLICY_DECISION(decision));
  const char* url = webkit_uri_request_get_uri(webkit_navigation_action_get_request(action));
  const int site = view == visible ? visible_site : page_site;
  if (type == WEBKIT_POLICY_DECISION_TYPE_NAVIGATION_ACTION && site >= 0 &&
      (site_for_uri(url) == site || challenge_uri(url)))
    return FALSE;
  webkit_policy_decision_ignore(decision);
  return TRUE;
}

static void close_page() {
  if (!page) return;
  webkit_web_view_stop_loading(page);
  gtk_widget_destroy(GTK_WIDGET(page));
  g_clear_object(&page);
  page_site = -1;
}

static void page_ready(GObject* source, GAsyncResult* result, gpointer data) {
  g_autoptr(FlMethodCall) call = FL_METHOD_CALL(data);
  g_autoptr(JSCValue) value = webkit_web_view_evaluate_javascript_finish(
      WEBKIT_WEB_VIEW(source), result, nullptr);
  // A readSite result belongs to its method call even if the user closed
  // the visible window while WebKit was returning the sample.
  const bool site_read = !g_strcmp0(fl_method_call_get_name(call), "readSite");
  if (!value || !jsc_value_is_string(value) || (!site_read && source != G_OBJECT(page))) {
    fl_method_call_respond_success(call, nullptr, nullptr);
    return;
  }
  g_autofree gchar* json = jsc_value_to_string(value);
  g_autoptr(FlValue) text = fl_value_new_string(json);
  fl_method_call_respond_success(call, text, nullptr);
}

static void media_cookies(GObject* source, GAsyncResult* result, gpointer data) {
  g_autoptr(FlMethodCall) call = FL_METHOD_CALL(data);
  g_autoptr(GError) error = nullptr;
  GList* cookies = webkit_cookie_manager_get_cookies_finish(
      WEBKIT_COOKIE_MANAGER(source), result, &error);
  if (error) {
    fl_method_call_respond_error(call, "cookie_lookup", "Cookie store unavailable", nullptr, nullptr);
    return;
  }
  g_autoptr(GString) header = g_string_new(nullptr);
  for (auto* item = cookies; item; item = item->next) {
    auto* cookie = static_cast<SoupCookie*>(item->data);
    if (header->len) g_string_append(header, "; ");
    g_string_append_printf(header, "%s=%s", soup_cookie_get_name(cookie), soup_cookie_get_value(cookie));
    soup_cookie_free(cookie);
  }
  g_list_free(cookies);
  g_autoptr(FlValue) value = fl_value_new_string(header->str);
  fl_method_call_respond_success(call, value, nullptr);
}

static void site_call(FlMethodChannel*, FlMethodCall* call, gpointer) {
  const char* method = fl_method_call_get_name(call);
  auto* args = fl_method_call_get_args(call);
  const char* arg = fl_value_get_type(args) == FL_VALUE_TYPE_STRING ?
      fl_value_get_string(args) : nullptr;
  if (!g_strcmp0(method, "mediaCookies") && arg && g_str_has_prefix(arg, "https://")) {
    auto* manager = webkit_web_context_get_cookie_manager(webkit_web_context_get_default());
    webkit_cookie_manager_get_cookies(manager, arg, nullptr, media_cookies, g_object_ref(call));
    return;
  }
  if (!g_strcmp0(method, "quit") || !g_strcmp0(method, "closePage")) {
    close_page();
    if (site_window && !g_strcmp0(method, "quit")) gtk_widget_destroy(site_window);
    fl_method_call_respond_success(call, nullptr, nullptr);
    if (!g_strcmp0(method, "quit")) g_application_quit(g_application_get_default());
  } else if (!g_strcmp0(method, "showSite") && !visible &&
             fl_value_get_type(args) == FL_VALUE_TYPE_LIST && fl_value_get_length(args) == 2) {
    const char* url = fl_value_get_string(fl_value_get_list_value(args, 0));
    visible_site = site_for_uri(url);
    if (visible_site < 0) {
      fl_method_call_respond_error(call, "url", "Invalid site", nullptr, nullptr);
      return;
    }
    site_window = gtk_window_new(GTK_WINDOW_TOPLEVEL);
    gtk_window_set_default_size(GTK_WINDOW(site_window), 960, 720);
    gtk_window_set_title(GTK_WINDOW(site_window), fl_value_get_string(fl_value_get_list_value(args, 1)));
    visible = WEBKIT_WEB_VIEW(webkit_web_view_new());
    gtk_container_add(GTK_CONTAINER(site_window), GTK_WIDGET(visible));
    g_signal_connect(visible, "decide-policy", G_CALLBACK(page_policy), nullptr);
    g_signal_connect(visible, "permission-request", G_CALLBACK(reject_permission), nullptr);
    g_signal_connect(site_window, "destroy", G_CALLBACK(site_closed), g_object_ref(call));
    gtk_widget_show_all(site_window);
    webkit_web_view_load_uri(visible, url);
  } else if (!g_strcmp0(method, "readSite") && arg && visible) {
    webkit_web_view_evaluate_javascript(visible, arg, -1, nullptr, nullptr, nullptr,
                                        page_ready, g_object_ref(call));
  } else if (!g_strcmp0(method, "clearSite") && !visible && !page) {
    auto* manager = webkit_web_context_get_website_data_manager(webkit_web_context_get_default());
    webkit_website_data_manager_clear(manager, WEBKIT_WEBSITE_DATA_ALL, 0, nullptr,
                                     cleared, g_object_ref(call));
  } else if (!g_strcmp0(method, "openPage") && site_for_uri(arg) >= 0) {
    close_page();
    page_site = site_for_uri(arg);
    page = WEBKIT_WEB_VIEW(g_object_ref_sink(webkit_web_view_new()));
    webkit_web_view_set_is_muted(page, TRUE);
    g_signal_connect(page, "decide-policy", G_CALLBACK(page_policy), nullptr);
    webkit_web_view_load_uri(page, arg);
    fl_method_call_respond_success(call, nullptr, nullptr);
  } else if (!g_strcmp0(method, "readPage") && arg && page) {
    webkit_web_view_evaluate_javascript(page, arg, -1, nullptr, nullptr, nullptr,
                                        page_ready, g_object_ref(call));
  } else {
    fl_method_call_respond_not_implemented(call, nullptr);
  }
}

static void register_site_session(FlView* view) {
  // WebKit persists only cookies with a site-provided expiry.
  g_autofree gchar* dir = g_build_filename(g_get_user_data_dir(), "app.lume.veil", "webkit", nullptr);
  if (g_mkdir_with_parents(dir, 0700) == 0) {
    g_autofree gchar* file = g_build_filename(dir, "cookies.sqlite", nullptr);
    auto* manager = webkit_web_context_get_cookie_manager(webkit_web_context_get_default());
    webkit_cookie_manager_set_persistent_storage(manager, file, WEBKIT_COOKIE_PERSISTENT_STORAGE_SQLITE);
  }
  g_autoptr(FlStandardMethodCodec) codec = fl_standard_method_codec_new();
  g_autoptr(FlMethodChannel) channel = fl_method_channel_new(
      fl_engine_get_binary_messenger(fl_view_get_engine(view)),
      "veil/desktop", FL_METHOD_CODEC(codec));
  fl_method_channel_set_method_call_handler(channel, site_call, nullptr, nullptr);
}
