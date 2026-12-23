/* Host check for patches/mlp1/0011-rcheevos-long-memref-chains.patch.
 *
 * Loads made-up achievement sets through RetroArch's bundled rc_client, the
 * way cheevos.c does at game start, with this file standing in for the server
 * and the emulated memory. Nothing here comes from a real game or account.
 *
 *   check SET DUMP
 *
 * SET is "long" (130 achievements with long AddAddress/AddSource chains) or
 * "mixed" (random definitions that use every operand type and flag). Prints
 * the load time in milliseconds, and writes everything the parser built plus
 * 300 frames of results to DUMP. The dump holds no pointers, so dumps from
 * two builds can be compared byte for byte.
 */
#include <stdarg.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>

#include "rc_client_internal.h"
#include "rcheevos/rc_internal.h"

#define FRAMES 300
#define RAM_SIZE 0x8000

static uint8_t ram[RAM_SIZE];
static uint32_t frame;
static FILE *out;

static void die(const char *msg)
{
   fprintf(stderr, "check: %s\n", msg);
   exit(2);
}

/* ----- text and random helpers ----- */

typedef struct { char *data; size_t len, cap; } text_t;

static void add(text_t *t, const char *fmt, ...)
{
   for (;;)
   {
      va_list ap;
      int n;
      va_start(ap, fmt);
      n = vsnprintf(t->data ? t->data + t->len : NULL, t->cap - t->len, fmt, ap);
      va_end(ap);
      if (n < 0)
         die("vsnprintf");
      if (t->len + (size_t)n < t->cap)
      {
         t->len += (size_t)n;
         return;
      }
      t->cap = (t->cap + (size_t)n + 1) * 2;
      if (!(t->data = (char*)realloc(t->data, t->cap)))
         die("out of memory");
   }
}

static uint32_t seed = 1;

static uint32_t rnd(uint32_t n)
{
   seed = seed * 1103515245u + 12345u;
   return ((seed >> 16) & 0x7fff) % n;
}

/* ----- the made-up sets ----- */

/* Each link reads a byte through a pointer and adds it to the sum. Every
 * tenth achievement sums the same table, so chains share long prefixes, and
 * the lengths differ so that chains of unequal depth are compared too. */
static void long_definition(text_t *t, unsigned i)
{
   unsigned links = 60 + (i * 7) % 90;
   unsigned table = 0x100 + (i % 10) * 0x200;
   unsigned l;

   for (l = 0; l < links; l++)
      add(t, "I:0xX%04x&33554431_A:%s0xH%04x%s_", 0x10 + (i % 3) * 4,
            (l % 16) == 15 ? "d" : "", table + l, (l % 5) == 4 ? "*2" : "");
   add(t, "M:0=%u", 100 + i);
}

enum { MEMORY = 0, CONSTANT = 1, RECALL = 2 };

static void mixed_operand(text_t *t, int kinds)
{
   static const char * const access[] = { "", "", "", "d", "p", "b", "~" };
   static const char * const size[]   = { "0xH", "0x ", "0xX", "0xW", "0xL",
         "0xU", "0xM", "0xT", "0xK", "0xI", "0xG", "fF", "fM" };
   uint32_t pick = rnd(8);

   if (pick == 0 && (kinds & CONSTANT))
      add(t, "%u", rnd(8));
   else if (pick == 1 && (kinds & CONSTANT))
      add(t, "f%u.5", rnd(4));
   else if (pick == 2 && (kinds & RECALL))
      add(t, "{recall}");
   else
      add(t, "%s%s%04x", access[rnd(7)], size[rnd(13)], rnd(12));
}

enum definition { TRIGGER, VALUE, RICH_PRESENCE };

/* The definitions stay clear of input that 12.1.0 mishandles with or without
 * the patch, most of it fixed upstream later, because the result would vary
 * from run to run: {recall} only follows a Remember in the same group;
 * Remember and SubSource only read memory (a remembered constant is compared
 * as a pointer, and a chain that starts with SubSource of {recall} takes a
 * pointer for a number); and rich presence values have no {recall} and no
 * constants in their chains (parsing those can use freed memory). */
static void mixed_definition(text_t *t, enum definition kind)
{
   static const char * const chain[]    = { "A:", "A:", "A:", "B:", "B:", "I:", "I:", "K:" };
   static const char * const hits[]     = { "C:", "D:", "N:", "O:", "Z:" };
   static const char * const leaf[]     = { "", "", "", "P:", "R:", "T:", "Q:" };
   static const char * const modifier[] = { "*", "/", "&", "^", "%", "+", "-" };
   static const char * const compare[]  = { "=", "!=", "<", "<=", ">", ">=" };
   unsigned groups = 1 + rnd(3), g;

   for (g = 0; g < groups; g++)
   {
      unsigned clauses = kind == TRIGGER ? 1 + rnd(4) : 1, c;
      int kinds = CONSTANT;
      if (g)
         add(t, "%s", kind == TRIGGER ? "S" : "$");
      for (c = 0; c < clauses; c++)
      {
         unsigned links = rnd(12), l;
         if (c)
            add(t, "_");
         for (l = 0; l < links; l++)
         {
            const char *flag;
            if (kind == TRIGGER && !rnd(8))
            {
               add(t, "%s", hits[rnd(5)]);
               mixed_operand(t, kinds);
               add(t, "%s", compare[rnd(6)]);
               mixed_operand(t, kinds);
               if (rnd(2))
                  add(t, ".%u.", 1 + rnd(5));
               add(t, "_");
               continue;
            }
            flag = chain[rnd(8)];
            add(t, "%s", flag);
            mixed_operand(t, kind == RICH_PRESENCE || strchr("BK", flag[0])
                  ? MEMORY : kinds);
            if (!rnd(3))
            {
               add(t, "%s", modifier[rnd(7)]);
               mixed_operand(t, kinds);
            }
            if (flag[0] == 'K' && kind != RICH_PRESENCE)
               kinds |= RECALL;
            add(t, "_");
         }
         if (kind != TRIGGER)
         {
            add(t, "M:");
            mixed_operand(t, kinds);
            continue;
         }
         add(t, "%s", leaf[rnd(7)]);
         mixed_operand(t, kinds);
         add(t, "%s", compare[rnd(6)]);
         mixed_operand(t, kinds);
         if (!rnd(3))
            add(t, ".%u.", 1 + rnd(9));
      }
   }
}

static void build_set(text_t *t, int mixed)
{
   unsigned count = mixed ? 400 : 130;
   unsigned i;

   add(t, "{\"Success\":true,\"GameId\":1,\"Title\":\"Check\",\"ConsoleId\":5,"
         "\"ImageIconUrl\":\"\",\"RichPresenceGameId\":1,\"RichPresencePatch\":\"");
   if (mixed)
   {
      add(t, "Format:V\\r\\nFormatType=VALUE\\r\\n\\r\\nDisplay:\\r\\n");
      for (i = 0; i < 40; i++)
      {
         add(t, "?0xH%04x=%u?", rnd(12), rnd(6));
         add(t, "a @V(");
         mixed_definition(t, RICH_PRESENCE);
         add(t, ") b @V(");
         mixed_definition(t, RICH_PRESENCE);
         add(t, ")\\r\\n");
      }
      add(t, "none\\r\\n");
   }
   add(t, "\",\"Sets\":[{\"AchievementSetId\":1,\"GameId\":1,\"Title\":null,"
         "\"Type\":\"core\",\"ImageIconUrl\":\"\",\"Achievements\":[");
   for (i = 0; i < count; i++)
   {
      add(t, "%s{\"ID\":%u,\"Title\":\"A\",\"Description\":\"D\",\"Flags\":3,"
            "\"Points\":1,\"MemAddr\":\"", i ? "," : "", i + 1);
      if (mixed)
         mixed_definition(t, TRIGGER);
      else
         long_definition(t, i);
      add(t, "\",\"Author\":\"a\",\"BadgeName\":\"1\",\"Created\":1,\"Modified\":1}");
   }
   add(t, "],\"Leaderboards\":[");
   for (i = 0; mixed && i < 60; i++)
   {
      add(t, "%s{\"ID\":%u,\"Title\":\"L\",\"Description\":\"D\",\"Mem\":\"STA:",
            i ? "," : "", i + 1);
      mixed_definition(t, TRIGGER);
      add(t, "::CAN:");
      mixed_definition(t, TRIGGER);
      add(t, "::SUB:");
      mixed_definition(t, TRIGGER);
      add(t, "::VAL:");
      mixed_definition(t, VALUE);
      add(t, "\",\"Format\":\"SCORE\"}");
   }
   add(t, "]}]}");
}

/* ----- stand-ins for the server, the clock and the emulated memory ----- */

static text_t set;

static void server_call(const rc_api_request_t *request,
      rc_client_server_callback_t callback, void *callback_data, rc_client_t *client)
{
   rc_api_server_response_t response;
   const char *post = request->post_data ? request->post_data : "";
   (void)client;

   memset(&response, 0, sizeof(response));
   response.http_status_code = 200;
   if (strstr(post, "r=login"))
      response.body = "{\"Success\":true,\"User\":\"check\",\"Token\":\"check\","
            "\"Score\":0,\"SoftcoreScore\":0,\"Messages\":0}";
   else if (strstr(post, "r=achievementsets"))
      response.body = set.data;
   else
      response.body = "{\"Success\":true}";
   response.body_length = strlen(response.body);
   callback(&response, callback_data);
}

static rc_clock_t fake_clock(const rc_client_t *client)
{
   (void)client;
   return frame * 16;
}

static uint32_t read_memory(uint32_t address, uint8_t *buffer, uint32_t num_bytes,
      rc_client_t *client)
{
   uint32_t i;
   (void)client;
   for (i = 0; i < num_bytes; i++)
      buffer[i] = ram[(address + i) % RAM_SIZE];
   return num_bytes;
}

static void expect_ok(int result, const char *error, rc_client_t *client, void *userdata)
{
   (void)client;
   if (result != RC_OK)
      die(error ? error : "request failed");
   *(int*)userdata = 1;
}

static void on_event(const rc_client_event_t *event, rc_client_t *client)
{
   (void)client;
   fprintf(out, "frame %u event %u ach %u lbd %u tracker %s\n", frame, event->type,
         event->achievement ? event->achievement->id : 0,
         event->leaderboard ? event->leaderboard->id : 0,
         event->leaderboard_tracker ? event->leaderboard_tracker->display : "-");
}

/* ----- the dump ----- */

static const rc_memrefs_t *pool;

/* A memref by its place in the shared lists: two achievements that share one
 * in one build have to share it in the other. */
static void dump_memref(const rc_memref_t *memref)
{
   const rc_memref_list_t *list;
   const rc_modified_memref_list_t *mlist;
   uint32_t index = 0;

   if (!memref)
   {
      fprintf(out, "null");
      return;
   }
   for (list = &pool->memrefs; list; index += list->count, list = list->next)
      if (memref >= list->items && memref < list->items + list->count)
      {
         fprintf(out, "m%u", index + (uint32_t)(memref - list->items));
         return;
      }
   for (index = 0, mlist = &pool->modified_memrefs; mlist;
         index += mlist->count, mlist = mlist->next)
   {
      const rc_modified_memref_t *mod = (const rc_modified_memref_t*)memref;
      if (mod >= mlist->items && mod < mlist->items + mlist->count)
      {
         fprintf(out, "x%u", index + (uint32_t)(mod - mlist->items));
         return;
      }
   }
   fprintf(out, "other(%u,%u,%x)", memref->value.memref_type, memref->value.size,
         memref->value.memref_type == RC_MEMREF_TYPE_VALUE ? 0 : memref->address);
}

static void dump_operand(const rc_operand_t *op)
{
   uint8_t kind = op->type == RC_OPERAND_RECALL ? op->memref_access_type : op->type;

   fprintf(out, " [%u %u %u ", op->type, op->size, op->memref_access_type);
   if (kind == RC_OPERAND_CONST)
      fprintf(out, "%u", op->value.num);
   else if (kind == RC_OPERAND_FP)
      fprintf(out, "%.17g", op->value.dbl);
   else
      dump_memref(op->value.memref);
   fprintf(out, "]");
}

static void dump_condset(const char *name, const rc_condset_t *condset)
{
   for (; condset; condset = condset->next)
   {
      const rc_condition_t *cond;
      fprintf(out, "  %s %u/%u/%u/%u/%u/%u pause %u\n", name,
            condset->num_pause_conditions, condset->num_reset_conditions,
            condset->num_hittarget_conditions, condset->num_measured_conditions,
            condset->num_other_conditions, condset->num_indirect_conditions,
            condset->has_pause);
      for (cond = condset->conditions; cond; cond = cond->next)
      {
         /* is_combining is only ever read from operand1, and rcheevos leaves
          * it uninitialized on the constants it makes up itself. */
         fprintf(out, "    t%u o%u c%u h%u/%u j%u", cond->type, cond->oper,
               cond->optimized_comparator, cond->current_hits, cond->required_hits,
               cond->operand1.is_combining);
         dump_operand(&cond->operand1);
         dump_operand(&cond->operand2);
         fprintf(out, "\n");
      }
   }
}

static void dump_trigger(const char *name, const rc_trigger_t *trigger)
{
   fprintf(out, " %s state %u measured %u/%u percent %u hits %u\n", name,
         trigger->state, trigger->measured_value, trigger->measured_target,
         trigger->measured_as_percent, trigger->has_hits);
   dump_condset("req", trigger->requirement);
   dump_condset("alt", trigger->alternative);
}

static void dump_value(const char *name, const rc_value_t *value)
{
   fprintf(out, " %s %s value %u prior %u type %u\n", name,
         value->name ? value->name : "-", value->value.value, value->value.prior,
         value->value.type);
   dump_condset("cond", value->conditions);
}

static void dump_game(const rc_client_game_info_t *game)
{
   const rc_client_subset_info_t *subset = game->subsets;
   const rc_memref_list_t *list;
   const rc_modified_memref_list_t *mlist;
   const rc_richpresence_t *rp;
   uint32_t i;

   pool = game->runtime.memrefs;
   for (list = &pool->memrefs; list; list = list->next)
      for (i = 0; i < list->count; i++)
         fprintf(out, "memref %x size %u type %u value %u prior %u\n",
               list->items[i].address, list->items[i].value.size,
               list->items[i].value.type, list->items[i].value.value,
               list->items[i].value.prior);
   for (mlist = &pool->modified_memrefs; mlist; mlist = mlist->next)
      for (i = 0; i < mlist->count; i++)
      {
         const rc_modified_memref_t *mod = &mlist->items[i];
         /* memref.address is left out: it repeats the modifier, and for a
          * {recall} modifier it holds half of a pointer. */
         fprintf(out, "modified op %u size %u type %u value %u prior %u",
               mod->modifier_type, mod->memref.value.size,
               mod->memref.value.type, mod->memref.value.value,
               mod->memref.value.prior);
         dump_operand(&mod->parent);
         dump_operand(&mod->modifier);
         fprintf(out, "\n");
      }

   for (i = 0; i < subset->public_.num_achievements; i++)
   {
      const rc_client_achievement_info_t *ach = &subset->achievements[i];
      fprintf(out, "achievement %u state %u bucket %u\n", ach->public_.id,
            ach->public_.state, ach->public_.bucket);
      if (ach->trigger)
         dump_trigger("trigger", ach->trigger);
   }
   for (i = 0; i < subset->public_.num_leaderboards; i++)
   {
      const rc_client_leaderboard_info_t *lbd = &subset->leaderboards[i];
      fprintf(out, "leaderboard %u state %u value %d\n", lbd->public_.id,
            lbd->public_.state, lbd->value);
      if (lbd->lboard)
      {
         dump_trigger("start", &lbd->lboard->start);
         dump_trigger("cancel", &lbd->lboard->cancel);
         dump_trigger("submit", &lbd->lboard->submit);
         dump_value("value", &lbd->lboard->value);
      }
   }

   rp = game->runtime.richpresence ? game->runtime.richpresence->richpresence : NULL;
   if (rp)
   {
      const rc_richpresence_display_t *display;
      const rc_value_t *value;
      for (display = rp->first_display; display; display = display->next)
      {
         const rc_richpresence_display_part_t *part;
         dump_trigger("display", &display->trigger);
         for (part = display->display; part; part = part->next)
         {
            fprintf(out, "  part %u %s", part->display_type, part->text ? part->text : "-");
            dump_operand(&part->value);
            fprintf(out, "\n");
         }
      }
      for (value = rp->values; value; value = value->next)
         dump_value("variable", value);
   }
}

int main(int argc, char **argv)
{
   rc_client_t *client;
   const rc_client_subset_info_t *subset;
   struct timespec start, stop;
   uint32_t i, active = 0, frames_seed;
   int logged_in = 0, loaded = 0, mixed;
   char rp[256];

   if (argc != 3)
      die("usage: check long|mixed DUMP");
   mixed = !strcmp(argv[1], "mixed");
   if (!(out = fopen(argv[2], "w")))
      die("cannot write the dump");

   build_set(&set, mixed);
   frames_seed = seed;

   client = rc_client_create(read_memory, server_call);
   rc_client_set_event_handler(client, on_event);
   rc_client_set_get_time_millisecs_function(client, fake_clock);
   rc_client_set_spectator_mode_enabled(client, 1); /* evaluate, never submit */
   rc_client_begin_login_with_token(client, "check", "check", expect_ok, &logged_in);
   if (!logged_in)
      die("the stand-in login did not finish");

   clock_gettime(CLOCK_MONOTONIC, &start);
   rc_client_begin_load_game(client, "0123456789abcdef0123456789abcdef", expect_ok, &loaded);
   clock_gettime(CLOCK_MONOTONIC, &stop);
   if (!loaded || !client->game)
      die("the set did not load");

   dump_game(client->game);

   seed = frames_seed;
   for (frame = 1; frame <= FRAMES; frame++)
   {
      for (i = 0; i < 6; i++)
         ram[rnd(mixed ? 16 : 0x1600)] = (uint8_t)rnd(mixed ? 6 : 256);
      rc_client_do_frame(client);
      rc_client_get_rich_presence_message(client, rp, sizeof(rp));
      fprintf(out, "frame %u rp %s\n", frame, rp);
   }
   dump_game(client->game);

   subset = client->game->subsets;
   for (i = 0; i < subset->public_.num_achievements; i++)
      if (subset->achievements[i].trigger)
         active++;
   printf("%.1f %u %u %u\n",
         (stop.tv_sec - start.tv_sec) * 1e3 + (stop.tv_nsec - start.tv_nsec) / 1e6,
         active, subset->public_.num_achievements,
         rc_memrefs_count_modified_memrefs(client->game->runtime.memrefs));

   rc_client_destroy(client); /* still raises events, which go to the dump */
   if (fclose(out))
      die("cannot finish the dump");
   free(set.data);
   return 0;
}
