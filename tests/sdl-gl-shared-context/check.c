/* Focused check for the sdl-gl-shared-context patch. Builds the patched
 * gfx/drivers_context/sdl_gl_ctx.c against RetroArch's own headers and a stub
 * SDL that keeps track of contexts, then drives the gfx_ctx_sdl_gl vtable the
 * way gl2 does for a core that set RETRO_ENVIRONMENT_SET_HW_SHARED_CONTEXT:
 * bind_hw_render(true) before the video mode is set, then back and forth
 * around every frame.
 *
 * Without the patch bind_hw_render is NULL. gl2 and glcore call it unchecked,
 * so such a core crashed RetroArch as its game loaded.
 *
 * Run through scripts/check-sdl-gl-shared-context-patch.sh, which shares the
 * stub SDL and EGL headers of tests/wayland-swap-interval. */
#include <stdarg.h>
#include <stdio.h>
#include <string.h>

#include <EGL/egl.h>

#include SDL_GL_CTX_SOURCE

/* --- stub SDL ----------------------------------------------------------- */

#define MAX_CONTEXTS 8

static int   made;                     /* contexts created so far */
static int   alive[MAX_CONTEXTS + 1];
static int   shares[MAX_CONTEXTS + 1]; /* the context each one shares with */
static int   current;                  /* 0: none */
static int   share_next;
static int   fail_context;             /* refuse to create this one */
static int   window;

#define CTX(id) ((SDL_GLContext)(uintptr_t)(id))
#define ID(ctx) ((int)(uintptr_t)(ctx))

SDL_Window *SDL_CreateWindow(const char *title, int x, int y, int w, int h,
      Uint32 flags) { return (SDL_Window*)&window; }

SDL_GLContext SDL_GL_CreateContext(SDL_Window *win)
{
   if (made + 1 == fail_context || made == MAX_CONTEXTS)
      return NULL;
   made++;
   alive[made]  = 1;
   shares[made] = share_next ? current : 0;
   current      = made;               /* as SDL does */
   return CTX(made);
}

void SDL_GL_DeleteContext(SDL_GLContext context)
{
   if (ID(context) == current)
      current = 0;
   alive[ID(context)]--;
}

int SDL_GL_MakeCurrent(SDL_Window *win, SDL_GLContext context)
{
   current = ID(context);
   return 0;
}

int SDL_GL_SetAttribute(SDL_GLattr attr, int value)
{
   if (attr == SDL_GL_SHARE_WITH_CURRENT_CONTEXT)
      share_next = value;
   return 0;
}

static int video_up;
int SDL_Init(Uint32 flags) { video_up = 1; return 0; }
int SDL_InitSubSystem(Uint32 flags) { video_up = 1; return 0; }
Uint32 SDL_WasInit(Uint32 flags) { return video_up ? SDL_INIT_VIDEO : 0; }
void SDL_QuitSubSystem(Uint32 flags) { video_up = 0; }
const char *SDL_GetError(void) { return "stub"; }
const char *SDL_GetCurrentVideoDriver(void) { return "x11"; }
int SDL_GL_SetSwapInterval(int interval) { return 0; }
int SDL_GL_GetSwapInterval(void) { return 0; }
void SDL_GL_SwapWindow(SDL_Window *win) { }
void SDL_DestroyWindow(SDL_Window *w) { }
void SDL_SetWindowSize(SDL_Window *w, int width, int height) { }
int SDL_SetWindowFullscreen(SDL_Window *w, Uint32 flags) { return 0; }
void *SDL_GL_GetProcAddress(const char *proc) { return NULL; }
int SDL_GetCurrentDisplayMode(int i, SDL_DisplayMode *mode) { return -1; }
Uint32 SDL_GetWindowFlags(SDL_Window *w) { return 0; }
void SDL_PumpEvents(void) { }
int SDL_PeepEvents(SDL_Event *events, int numevents,
      SDL_eventaction action, Uint32 min_type, Uint32 max_type) { return 0; }
void SDL_SetWindowTitle(SDL_Window *w, const char *title) { }
int SDL_ShowCursor(int toggle) { return 0; }

EGLDisplay eglGetCurrentDisplay(void) { return EGL_NO_DISPLAY; }
EGLSurface eglGetCurrentSurface(EGLint readdraw) { return EGL_NO_SURFACE; }
EGLBoolean eglSurfaceAttrib(EGLDisplay dpy, EGLSurface surface,
      EGLint attribute, EGLint value) { return 0; }
EGLBoolean eglQuerySurface(EGLDisplay dpy, EGLSurface surface,
      EGLint attribute, EGLint *value) { return 0; }

/* --- RetroArch ---------------------------------------------------------- */

static settings_t settings;
static video_driver_state_t video_state;

settings_t *config_get_ptr(void) { return &settings; }
video_driver_state_t *video_state_get_ptr(void) { return &video_state; }
uintptr_t video_driver_display_userdata_get(void) { return 0; }
size_t video_driver_get_window_title(char *s, size_t len) { return 0; }
void RARCH_LOG(const char *fmt, ...) { }
void RARCH_WARN(const char *fmt, ...) { }

/* --- checks ------------------------------------------------------------- */

static int failures;

#define CHECK(cond, ...) do { \
   if (!(cond)) { \
      failures++; \
      printf("FAIL %s:%d: ", __FILE__, __LINE__); \
      printf(__VA_ARGS__); \
      printf("\n"); \
   } \
} while (0)

static void reset(void)
{
   made = current = share_next = fail_context = 0;
   memset(alive, 0, sizeof(alive));
   memset(shares, 0, sizeof(shares));
}

static int living(void)
{
   int i, n = 0;
   for (i = 1; i <= MAX_CONTEXTS; i++)
   {
      CHECK(alive[i] == 0 || alive[i] == 1, "context %d deleted twice", i);
      n += alive[i] == 1;
   }
   return n;
}

static void *open_driver(void)
{
   void *ctx;
   reset();
   gfx_ctx_sdl_gl.bind_api(NULL, GFX_CTX_OPENGL_ES_API, 3, 1);
   ctx = gfx_ctx_sdl_gl.init(NULL);
   CHECK(ctx != NULL, "init failed");
   return ctx;
}

int main(void)
{
   void *ctx;

   if (!gfx_ctx_sdl_gl.bind_hw_render)
   {
      printf("FAIL bind_hw_render is NULL, and gl2 calls it unchecked\n");
      return 1;
   }

   /* A core with a context of its own. */
   ctx = open_driver();
   gfx_ctx_sdl_gl.bind_hw_render(ctx, true);
   CHECK(current == 0, "bound a context before there was one");
   CHECK(gfx_ctx_sdl_gl.set_video_mode(ctx, 960, 720, false), "video mode");
   CHECK(made == 2, "%d context(s) created, want 2", made);
   CHECK(shares[1] == 0 && shares[2] == 1,
         "the core's context shares with %d, want 1", shares[2]);
   CHECK(share_next == 0, "sharing left on for the next context");
   CHECK(current == 1, "the driver's context is not current after set-up");
   gfx_ctx_sdl_gl.bind_hw_render(ctx, true);
   CHECK(current == 2, "true did not bind the core's context");
   gfx_ctx_sdl_gl.bind_hw_render(ctx, false);
   CHECK(current == 1, "false did not bind the driver's context");

   /* A second mode set keeps both, with the objects in them. */
   CHECK(gfx_ctx_sdl_gl.set_video_mode(ctx, 1280, 720, false), "second mode");
   CHECK(living() == 2, "%d contexts after a second mode", living());
   gfx_ctx_sdl_gl.destroy(ctx);
   CHECK(living() == 0, "%d context(s) left after destroy", living());

   /* Every other core: one context, as before. */
   ctx = open_driver();
   CHECK(gfx_ctx_sdl_gl.set_video_mode(ctx, 960, 720, false), "video mode");
   CHECK(made == 1, "%d context(s) for a core that shares, want 1", made);
   CHECK(current == 1, "the only context is not current");
   gfx_ctx_sdl_gl.destroy(ctx);
   CHECK(living() == 0, "%d context(s) left after destroy", living());

   /* No second context to be had: the mode fails, so nothing draws into the
    * driver's context by mistake. */
   ctx = open_driver();
   fail_context = 2;
   gfx_ctx_sdl_gl.bind_hw_render(ctx, true);
   CHECK(!gfx_ctx_sdl_gl.set_video_mode(ctx, 960, 720, false),
         "the mode was set without the core's context");
   gfx_ctx_sdl_gl.destroy(ctx);        /* as gl2 does when the mode fails */
   CHECK(living() == 0, "%d context(s) left after a failed mode", living());

   if (failures)
   {
      printf("%d check(s) failed\n", failures);
      return 1;
   }
   printf("PASS sdl-gl-shared-context-patch-test\n");
   return 0;
}
