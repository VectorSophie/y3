/* What the OCaml standard library does not give the toolchain: Korean on a Windows console
   whatever its code page, and a monotonic clock. */
#include <caml/alloc.h>
#include <caml/memory.h>
#include <caml/mlvalues.h>
#include <caml/signals.h>

#ifdef _WIN32
#define WIN32_LEAN_AND_MEAN
#include <windows.h>
#include <stdlib.h>

static UINT original_output;

static void restore_console(void) { SetConsoleOutputCP(original_output); }

/* Output is UTF-8 while we run; the console's own code page comes back afterwards. */
value y3_use_unicode_console(value unit) {
  DWORD mode;
  (void)unit;
  if (original_output == 0 && (GetConsoleMode(GetStdHandle(STD_OUTPUT_HANDLE), &mode) || GetConsoleMode(GetStdHandle(STD_ERROR_HANDLE), &mode))) {
    original_output = GetConsoleOutputCP();
    if (original_output != 0 && SetConsoleOutputCP(CP_UTF8)) atexit(restore_console);
  }
  return Val_unit;
}

/* The next line typed, as UTF-8; None at the end (Ctrl-Z). */
value y3_read_console(value unit) {
  CAMLparam1(unit);
  CAMLlocal1(text);
  wchar_t wide[4096];
  char utf8[3 * 4096];
  DWORD read = 0;
  BOOL ok;
  int length;
  caml_enter_blocking_section();
  ok = ReadConsoleW(GetStdHandle(STD_INPUT_HANDLE), wide, 4096, &read, NULL);
  length = ok && read > 0 && wide[0] != 26 ? WideCharToMultiByte(CP_UTF8, 0, wide, (int)read, utf8, sizeof utf8, NULL, NULL) : 0;
  caml_leave_blocking_section();
  if (length <= 0) CAMLreturn(Val_none);
  text = caml_alloc_initialized_string(length, utf8);
  CAMLreturn(caml_alloc_some(text));
}

value y3_monotonic_nanos(value unit) {
  LARGE_INTEGER ticks, frequency;
  (void)unit;
  QueryPerformanceCounter(&ticks);
  QueryPerformanceFrequency(&frequency);
  return caml_copy_int64((ticks.QuadPart / frequency.QuadPart) * 1000000000LL + (ticks.QuadPart % frequency.QuadPart) * 1000000000LL / frequency.QuadPart);
}

#else
#include <time.h>

value y3_use_unicode_console(value unit) { (void)unit; return Val_unit; }
value y3_read_console(value unit) { (void)unit; return Val_none; }

value y3_monotonic_nanos(value unit) {
  struct timespec now;
  (void)unit;
  clock_gettime(CLOCK_MONOTONIC, &now);
  return caml_copy_int64((int64_t)now.tv_sec * 1000000000LL + now.tv_nsec);
}
#endif
