// Smoke test of commonly used Windows SDK headers.

#ifdef _MSC_VER

#define SECURITY_WIN32 // required by sspi.h

#include <winsock2.h> // must precede windows.h, which otherwise includes the conflicting winsock.h
#include <ws2tcpip.h>
#include <windows.h>

#include <aclapi.h>
#include <activscp.h>
#include <appmodel.h>
#include <audioclient.h>
#include <bcrypt.h>
#include <bluetoothapis.h>
#include <cfgmgr32.h>
#include <combaseapi.h>
#include <commctrl.h>
#include <commdlg.h>
#include <d2d1effects.h>
#include <d2d1_3.h>
#include <d3d10_1.h>
#include <d3d11on12.h>
#include <d3d11_4.h>
#include <d3d12.h>
#include <d3d9.h>
#include <d3dcompiler.h>
#include <dbgeng.h>
#include <dbt.h>
#include <dinput.h>
#include <dsgetdc.h>
#include <dsound.h>
#include <dwmapi.h>
#include <dxgi1_6.h>
#include <dxva2api.h>
#include <evntprov.h>
#include <evntrace.h>
#include <functiondiscoverykeys.h>
#include <fwpmu.h>
#include <hidpi.h>
#include <hidsdi.h>
#include <http.h>
#include <icm.h>
#include <imm.h>
#include <iphlpapi.h>
#include <knownfolders.h>
#include <lm.h>
#include <lmshare.h>
#include <locationapi.h>
#include <mfapi.h>
#include <mfidl.h>
#include <mfreadwrite.h>
#include <mmdeviceapi.h>
#include <mmsystem.h>
#include <msctf.h>
#include <msi.h>
#include <mswsock.h>
#include <msxml6.h>
#include <natupnp.h>
#include <ncrypt.h>
#include <netfw.h>
#include <netlistmgr.h>
#include <ntdsapi.h>
#include <ntsecapi.h>
#include <ole2.h>
#include <oleacc.h>
#include <oledb.h>
#include <pathcch.h>
#include <pdh.h>
#include <powrprof.h>
#include <processsnapshot.h>
#include <propkey.h>
#include <propsys.h>
#include <propvarutil.h>
#include <psapi.h>
#include <richedit.h>
#include <roapi.h>
#include <robuffer.h>
#include <sapi.h>
#include <sddl.h>
#include <sensorsapi.h>
#include <setupapi.h>
#include <shellapi.h>
#include <shellscalingapi.h>
#include <shlobj.h>
#include <shlwapi.h>
#include <shobjidl.h>
#include <softpub.h>
#include <sqlext.h>
#include <sspi.h>
#include <taskschd.h>
#include <tdh.h>
#include <thumbcache.h>
#include <tlhelp32.h>
#include <uiautomation.h>
#include <upnp.h>
#include <urlmon.h>
#include <userenv.h>
#include <uxtheme.h>
#include <versionhelpers.h>
#include <virtdisk.h>
#include <vss.h>
#include <wbemidl.h>
#include <werapi.h>
#include <wia.h>
#include <winbio.h>
#include <wincodec.h>
#include <wincred.h>
#include <wincrypt.h>
#include <windns.h>
#include <windowsx.h>
#include <winevt.h>
#include <winhttp.h>
#include <wininet.h>
#include <winioctl.h>
#include <winnetwk.h>
#include <winperf.h>
#include <winscard.h>
#include <winspool.h>
#include <winstring.h>
#include <winsvc.h>
#include <winternl.h>
#include <wintrust.h>
#include <winusb.h>
#include <wlanapi.h>
#include <wmcodecdsp.h>
#include <wsdapi.h>
#include <wtsapi32.h>
#include <xaudio2.h>
#include <xinput.h>

#if 0 // dbghelp.h(3747): Error: no type-specifier for parameter
#include <dbghelp.h>
#endif

#if 0 // strsafe.h(1251): Error: found `__pragma` instead of statement
#include <strsafe.h>
#endif

#if 0 // webservices.h(695): Error: no members for anonymous enum
#include <webservices.h>
#endif

#if 0 // mstcpip.h(923): Error: undefined identifier `__builtin_alignof`
#include <mstcpip.h>
#endif

#if 0 // winldap.h(2490): Error: expected identifier for declarator (`_cdecl`)
#include <winldap.h>
#endif

#if 0 // -m32: esent.h(70): Error: illegal combination of type specifiers (`__w64`)
#include <esent.h>
#endif

#if 0 // sqloledb.h(67): Error: overlapping initialization for field `guid` and `pguid`
#include <sqloledb.h>
#endif

#if 0 // windows.storage.provider.h(5044): Error: enum is incomplete without members
#include <windows.graphics.capture.interop.h>
#endif

#if 0 // kbd.h: Error: Outside Unicode code space
#include <kbd.h>
#endif

#endif
