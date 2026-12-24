#pragma once
#include <flutter_linux/flutter_linux.h>
#include <webkit2/webkit2.h>

// The Dart reader serializes loads. Use the same default WebKit context as
// the visible sign-in window. Never copy the cookie store into Dart.
static WebKitWebView* page = nullptr;
static int page_site = -1;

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

static gboolean page_policy(WebKitWebView*, WebKitPolicyDecision* decision,
                            WebKitPolicyDecisionType type, gpointer) {
  if (type == WEBKIT_POLICY_DECISION_TYPE_RESPONSE) return FALSE;
  auto* action = webkit_navigation_policy_decision_get_navigation_action(
      WEBKIT_NAVIGATION_POLICY_DECISION(decision));
  if (type == WEBKIT_POLICY_DECISION_TYPE_NAVIGATION_ACTION &&
      site_for_uri(webkit_uri_request_get_uri(webkit_navigation_action_get_request(action))) == page_site)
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
  if (!value || !jsc_value_is_string(value) || source != G_OBJECT(page)) {
    fl_method_call_respond_success(call, nullptr, nullptr);
    return;
  }
  g_autofree gchar* json = jsc_value_to_string(value);
  g_autoptr(FlValue) text = fl_value_new_string(json);
  fl_method_call_respond_success(call, text, nullptr);
}

static void site_call(FlMethodChannel*, FlMethodCall* call, gpointer) {
  const char* method = fl_method_call_get_name(call);
  auto* args = fl_method_call_get_args(call);
  const char* arg = fl_value_get_type(args) == FL_VALUE_TYPE_STRING ?
      fl_value_get_string(args) : nullptr;
  if (!g_strcmp0(method, "quit") || !g_strcmp0(method, "closePage")) {
    close_page();
    fl_method_call_respond_success(call, nullptr, nullptr);
    if (!g_strcmp0(method, "quit")) g_application_quit(g_application_get_default());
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
