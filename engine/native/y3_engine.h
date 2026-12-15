/* The Y3 engine as a C library (docs/internals/native-interface.md).

   One thread owns the engine: it calls y3_engine_start, and then makes every
   y3_engine_call itself. A host keeps a thread for this and sends it requests, so nothing
   outside ever waits on the OCaml runtime. y3_engine_cancel may be called from any thread.

   Text is UTF-8 and need not end in a zero byte. An answer belongs to the caller until it
   gives it back with y3_engine_free. No OCaml value ever crosses this boundary. */
#ifndef Y3_ENGINE_H
#define Y3_ENGINE_H
#include <stddef.h>
#include <stdint.h>

#ifdef _WIN32
#define Y3_API __declspec(dllexport)
#else
#define Y3_API __attribute__((visibility("default")))
#endif

/* The version of this interface. A host refuses a library with another one. */
#define Y3_ENGINE_ABI 1
Y3_API int y3_engine_abi(void);

/* Starts the runtime on this thread: 1 when it is ready (again: no effect), 0 when it could
   not start, or another thread owns it. */
Y3_API int y3_engine_start(void);

/* Answers one request, a JSON object (the engine protocol). Always an answer: a fault in the
   engine is {"error": …}, a cancelled request {"cancelled": true}. NULL only when there is
   no memory for it. Tickets number the host's requests, rising. */
Y3_API char *y3_engine_call(const char *request, size_t length, uint64_t ticket, size_t *answer_length);
Y3_API void y3_engine_free(char *answer);

/* Gives up on every request with a ticket up to this one, running or still to come. */
Y3_API void y3_engine_cancel(uint64_t ticket);

/* Ends the runtime, on the thread that owns it. It cannot start again in this process. */
Y3_API void y3_engine_stop(void);
#endif
