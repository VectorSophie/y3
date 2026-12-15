/* The C side of the interface: copies in and out, the owning thread, and cancellation. */
#include "y3_engine.h"
#include <stdatomic.h>
#include <stdlib.h>
#include <string.h>
#include <caml/alloc.h>
#include <caml/callback.h>
#include <caml/memory.h>
#include <caml/mlvalues.h>
#include <caml/printexc.h>

#ifdef _WIN32
#define WIN32_LEAN_AND_MEAN
#include <windows.h>
static uint64_t this_thread(void) { return GetCurrentThreadId(); }
#else
#include <pthread.h>
static uint64_t this_thread(void) { return (uint64_t)(uintptr_t)pthread_self(); }
#endif

static _Atomic uint64_t owner;          /* the thread that started the runtime; 0: none yet */
static _Atomic uint64_t running;        /* the ticket being answered */
static _Atomic uint64_t cancelled_upto;
static int ready;

/* Polled by the engine between steps; it touches no OCaml memory. */
value y3_is_cancelled(value unit) {
  (void)unit;
  return Val_bool(atomic_load_explicit(&running, memory_order_relaxed) <= atomic_load_explicit(&cancelled_upto, memory_order_relaxed));
}

int y3_engine_abi(void) { return Y3_ENGINE_ABI; }

int y3_engine_start(void) {
  static char_os name[] = {'y', '3', 0};
  static char_os *argv[] = {name, NULL};
  uint64_t none = 0;
  if (!atomic_compare_exchange_strong(&owner, &none, this_thread())) return ready && atomic_load(&owner) == this_thread();
  ready = !Is_exception_result(caml_startup_exn(argv)) && caml_named_value("y3_call") != NULL;
  return ready;
}

static char *copy(const char *text, size_t length, size_t *answer_length) {
  char *out = malloc(length + 1);
  if (out == NULL) return NULL;
  memcpy(out, text, length);
  out[length] = 0;
  if (answer_length != NULL) *answer_length = length;
  return out;
}

static char *fault(const char *text, size_t *answer_length) { return copy(text, strlen(text), answer_length); }

/* The OCaml values of a call, registered with the collector while they are alive. */
static char *answer(const char *request, size_t length, size_t *answer_length) {
  CAMLparam0();
  CAMLlocal2(argument, result);
  char *out;
  argument = caml_alloc_initialized_string(length, request);
  result = caml_callback_exn(*caml_named_value("y3_call"), argument);
  if (Is_exception_result(result)) {
    /* The OCaml side answers for every exception: only a fault in answering gets here. */
    out = fault("{\"error\":\"the engine failed to answer\"}", answer_length);
  } else {
    out = copy(String_val(result), caml_string_length(result), answer_length);
  }
  CAMLreturnT(char *, out);
}

char *y3_engine_call(const char *request, size_t length, uint64_t ticket, size_t *answer_length) {
  if (!ready || atomic_load(&owner) != this_thread()) return fault("{\"error\":\"the engine is called from a thread that does not own it\"}", answer_length);
  atomic_store(&running, ticket);
  if (ticket <= atomic_load(&cancelled_upto)) return fault("{\"cancelled\":true}", answer_length);
  return answer(request, length, answer_length);
}

void y3_engine_free(char *text) { free(text); }

void y3_engine_cancel(uint64_t ticket) {
  uint64_t now = atomic_load(&cancelled_upto);
  while (now < ticket && !atomic_compare_exchange_weak(&cancelled_upto, &now, ticket)) {}
}

void y3_engine_stop(void) {
  if (ready && atomic_load(&owner) == this_thread()) {
    ready = 0;
    caml_shutdown();
  }
}
