/* WIN-1 (kit.py): starts exe\arguments.exe with non-ASCII arguments and environment as wide strings, so that the result does
 * not depend on the code page cmd reads run.bat in. The same arguments and variables as ARGS and ENV of kit.py. */
#include <process.h>
#include <stdlib.h>
#include <wchar.h>

int main(void) {
  _wputenv(L"IOB_SET=vé 1");
  _wputenv(L"IOB_EQ=a=b");
  return (int)_wspawnl(_P_WAIT, L"exe\\arguments.exe", L"arguments", L"\"a b\"", L"é€", L"日本語", L"*.c", L"last", NULL);
}
