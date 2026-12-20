#include <haishin_kit/haishin_kit_plugin.h>
#include "../native/texture_frame.h"

#include <epoxy/gl.h>
#include <map>

using haishin_kit::Frame;
using haishin_kit::FrameApi;

// Allocate and retire the texture in a GDK share context on the platform
// thread. Flutter's raster thread uploads into the same texture object.
typedef struct {
  FlTextureGL parent;
  Frame* frame;
  GdkGLContext* context;
  GLuint name;
  int width;
  int height;
} HkTexture;
typedef FlTextureGLClass HkTextureClass;
G_DEFINE_TYPE(HkTexture, hk_texture, fl_texture_gl_get_type())

static gboolean populate(FlTextureGL* texture, uint32_t* target, uint32_t* name,
                         uint32_t* width, uint32_t* height, GError**) {
  auto* self = reinterpret_cast<HkTexture*>(texture);
  auto* frame = self->frame;
  if (!glIsTexture(self->name)) {
    frame->size.store(-1);
    return FALSE;
  }
  if (frame->Refresh()) {
    GLint previous = 0;
    glGetIntegerv(GL_TEXTURE_BINDING_2D, &previous);
    glBindTexture(GL_TEXTURE_2D, self->name);
    if (self->width != frame->width || self->height != frame->height) {
      self->width = frame->width;
      self->height = frame->height;
      glTexImage2D(GL_TEXTURE_2D, 0, GL_RGBA8, self->width, self->height,
                   0, GL_RGBA, GL_UNSIGNED_BYTE, frame->pixels);
    } else {
      glTexSubImage2D(GL_TEXTURE_2D, 0, 0, 0, self->width, self->height,
                      GL_RGBA, GL_UNSIGNED_BYTE, frame->pixels);
    }
    glBindTexture(GL_TEXTURE_2D, previous);
  }
  *target = GL_TEXTURE_2D;
  *name = self->name;
  *width = self->width;
  *height = self->height;
  return TRUE;
}

static GdkGLContext* save_context() {
  auto* current = gdk_gl_context_get_current();
  if (current) g_object_ref(current);
  return current;
}

static void restore_context(GdkGLContext* previous) {
  if (previous) {
    gdk_gl_context_make_current(previous);
    g_object_unref(previous);
  } else {
    gdk_gl_context_clear_current();
  }
}

struct RetiredTexture { GdkGLContext* context; GLuint name; };

static gboolean retire(gpointer data) {
  auto* self = static_cast<RetiredTexture*>(data);
  auto* previous = save_context();
  gdk_gl_context_make_current(self->context);
  if (gdk_gl_context_get_current() == self->context)
    glDeleteTextures(1, &self->name);
  restore_context(previous);
  g_object_unref(self->context);
  g_free(self);
  return G_SOURCE_REMOVE;
}

static void hk_texture_finalize(GObject* object) {
  auto* self = reinterpret_cast<HkTexture*>(object);
  delete self->frame;
  if (self->context) {
    auto* resource = g_new0(RetiredTexture, 1);
    resource->context = self->context;
    resource->name = self->name;
    g_idle_add(retire, resource);
  }
  G_OBJECT_CLASS(hk_texture_parent_class)->finalize(object);
}

static void hk_texture_class_init(HkTextureClass* klass) {
  G_OBJECT_CLASS(klass)->finalize = hk_texture_finalize;
  FL_TEXTURE_GL_CLASS(klass)->populate = populate;
}

static void hk_texture_init(HkTexture*) {}

namespace {

class Textures {
 public:
  Textures(FlTextureRegistrar* registrar, FlView* view)
      : registrar_(FL_TEXTURE_REGISTRAR(g_object_ref(registrar))) {
    if (!view) return;
    auto* window = gtk_widget_get_window(GTK_WIDGET(view));
    if (!window) return;
    context_ = gdk_window_create_gl_context(window, nullptr);
    if (context_ && !gdk_gl_context_realize(context_, nullptr))
      g_clear_object(&context_);
  }

  ~Textures() {
    while (!textures_.empty()) Remove(textures_.begin()->first);
    g_clear_object(&context_);
    g_object_unref(registrar_);
  }

  int64_t Register(int session) {
    const auto& api = FrameApi::Get();
    if (!api.read || !api.release || !context_) return -1;
    auto* previous = save_context();
    gdk_gl_context_make_current(context_);
    if (gdk_gl_context_get_current() != context_) {
      restore_context(previous);
      return -1;
    }
    auto* texture = static_cast<HkTexture*>(g_object_new(hk_texture_get_type(), nullptr));
    texture->context = GDK_GL_CONTEXT(g_object_ref(context_));
    texture->frame = new Frame(session);
    texture->width = texture->height = 1;
    glGenTextures(1, &texture->name);
    glBindTexture(GL_TEXTURE_2D, texture->name);
    glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_MIN_FILTER, GL_LINEAR);
    glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_MAG_FILTER, GL_LINEAR);
    glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_WRAP_S, GL_CLAMP_TO_EDGE);
    glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_WRAP_T, GL_CLAMP_TO_EDGE);
    static constexpr uint8_t black[]{0, 0, 0, 255};
    glTexImage2D(GL_TEXTURE_2D, 0, GL_RGBA8, 1, 1, 0, GL_RGBA, GL_UNSIGNED_BYTE, black);
    glBindTexture(GL_TEXTURE_2D, 0);
    glFinish();
    restore_context(previous);
    if (!fl_texture_registrar_register_texture(registrar_, FL_TEXTURE(texture))) {
      g_object_unref(texture);
      return -1;
    }
    int64_t id = fl_texture_get_id(FL_TEXTURE(texture));
    textures_[id] = texture;
    return id;
  }

  void Remove(int64_t id) {
    auto it = textures_.find(id);
    if (it == textures_.end()) return;
    fl_texture_registrar_unregister_texture(registrar_, FL_TEXTURE(it->second));
    g_object_unref(it->second);
    textures_.erase(it);
  }

  int64_t Update(int64_t id) {
    auto it = textures_.find(id);
    if (it == textures_.end()) return -1;
    fl_texture_registrar_mark_texture_frame_available(registrar_, FL_TEXTURE(it->second));
    return it->second->frame->size.load();
  }

 private:
  GdkGLContext* context_ = nullptr;
  FlTextureRegistrar* registrar_;
  std::map<int64_t, HkTexture*> textures_;
};

void OnMethod(FlMethodChannel*, FlMethodCall* call, gpointer data) {
  auto* textures = static_cast<Textures*>(data);
  const auto* name = fl_method_call_get_name(call);
  auto* arg = fl_method_call_get_args(call);
  if (fl_value_get_type(arg) != FL_VALUE_TYPE_INT) {
    fl_method_call_respond_error(call, "INVALID_ARGUMENT", "Expected handle", nullptr, nullptr);
    return;
  }
  auto id = fl_value_get_int(arg);
  int64_t result = 0;
  if (g_str_equal(name, "register")) {
    result = textures->Register(static_cast<int>(id));
  } else if (g_str_equal(name, "update")) {
    result = textures->Update(id);
  } else if (g_str_equal(name, "unregister")) {
    textures->Remove(id);
  } else {
    fl_method_call_respond_not_implemented(call, nullptr);
    return;
  }
  g_autoptr(FlValue) value = fl_value_new_int(result);
  fl_method_call_respond_success(call, value, nullptr);
}

}  // namespace

void haishin_kit_plugin_register_with_registrar(FlPluginRegistrar* registrar) {
  g_autoptr(FlStandardMethodCodec) codec = fl_standard_method_codec_new();
  g_autoptr(FlMethodChannel) channel = fl_method_channel_new(
      fl_plugin_registrar_get_messenger(registrar),
      "com.haishinkit/desktop_texture", FL_METHOD_CODEC(codec));
  fl_method_channel_set_method_call_handler(
      channel, OnMethod, new Textures(fl_plugin_registrar_get_texture_registrar(registrar),
                                             fl_plugin_registrar_get_view(registrar)),
      [](gpointer data) { delete static_cast<Textures*>(data); });
}
