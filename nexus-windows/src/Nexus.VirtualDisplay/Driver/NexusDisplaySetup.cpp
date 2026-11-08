// NexusDisplaySetup.exe: installs or removes the Nexus Display driver. Nexus runs it elevated, once.
//
//   NexusDisplaySetup install <folder>    trust NexusDisplay.cer, create Root\NexusDisplay, install NexusDisplay.inf
//   NexusDisplaySetup uninstall <folder>  remove the device, the driver package and the certificate
//
// Exit code 0 is success. Otherwise it is the Win32 error.

#define NOMINMAX
#include <windows.h>
#include <setupapi.h>
#include <newdev.h>
#include <devguid.h>
#include <wincrypt.h>

#include <cwchar>
#include <fstream>
#include <iterator>
#include <string>
#include <vector>

namespace
{
    const wchar_t HardwareId[] = L"Root\\NexusDisplay";

    std::vector<BYTE> ReadFile(const std::wstring& path)
    {
        std::ifstream file(path, std::ios::binary);
        return std::vector<BYTE>(std::istreambuf_iterator<char>(file), std::istreambuf_iterator<char>());
    }

    DWORD ChangeCertificate(const std::wstring& folder, bool add)
    {
        auto bytes = ReadFile(folder + L"\\NexusDisplay.cer");
        if (bytes.empty())
        {
            return add ? ERROR_FILE_NOT_FOUND : ERROR_SUCCESS;
        }

        PCCERT_CONTEXT certificate = CertCreateCertificateContext(X509_ASN_ENCODING | PKCS_7_ASN_ENCODING, bytes.data(), static_cast<DWORD>(bytes.size()));
        if (!certificate)
        {
            return GetLastError();
        }

        DWORD result = ERROR_SUCCESS;
        // Root makes Windows trust the self-signed certificate; TrustedPublisher lets the driver install without a prompt.
        for (const wchar_t* storeName : { L"Root", L"TrustedPublisher" })
        {
            HCERTSTORE store = CertOpenStore(CERT_STORE_PROV_SYSTEM_W, 0, 0, CERT_SYSTEM_STORE_LOCAL_MACHINE, storeName);
            if (!store)
            {
                result = GetLastError();
                continue;
            }

            if (add)
            {
                if (!CertAddCertificateContextToStore(store, certificate, CERT_STORE_ADD_REPLACE_EXISTING, nullptr))
                {
                    result = GetLastError();
                }
            }
            else if (PCCERT_CONTEXT found = CertFindCertificateInStore(store, X509_ASN_ENCODING | PKCS_7_ASN_ENCODING, 0, CERT_FIND_EXISTING, certificate, nullptr))
            {
                CertDeleteCertificateFromStore(found);
            }

            CertCloseStore(store, 0);
        }

        CertFreeCertificateContext(certificate);
        return result;
    }

    bool HasOurId(HDEVINFO set, SP_DEVINFO_DATA& device)
    {
        wchar_t ids[1024] = {};
        if (!SetupDiGetDeviceRegistryPropertyW(set, &device, SPDRP_HARDWAREID, nullptr, reinterpret_cast<PBYTE>(ids), sizeof(ids) - sizeof(wchar_t), nullptr))
        {
            return false;
        }

        for (const wchar_t* id = ids; *id; id += wcslen(id) + 1)
        {
            if (_wcsicmp(id, HardwareId) == 0)
            {
                return true;
            }
        }

        return false;
    }

    // Calls `action` on every Root\NexusDisplay device, plugged in or not. Returns how many there were.
    template <typename Action>
    int ForEachDevice(Action action)
    {
        HDEVINFO set = SetupDiGetClassDevsW(&GUID_DEVCLASS_DISPLAY, nullptr, nullptr, 0);
        if (set == INVALID_HANDLE_VALUE)
        {
            return 0;
        }

        int count = 0;
        SP_DEVINFO_DATA device = { sizeof(device) };
        for (DWORD index = 0; SetupDiEnumDeviceInfo(set, index, &device); index++)
        {
            if (HasOurId(set, device))
            {
                count++;
                action(set, device);
            }
        }

        SetupDiDestroyDeviceInfoList(set);
        return count;
    }

    DWORD CreateDevice()
    {
        HDEVINFO set = SetupDiCreateDeviceInfoList(&GUID_DEVCLASS_DISPLAY, nullptr);
        if (set == INVALID_HANDLE_VALUE)
        {
            return GetLastError();
        }

        DWORD result = ERROR_SUCCESS;
        SP_DEVINFO_DATA device = { sizeof(device) };
        // The hardware id list is a double-null-terminated string.
        std::wstring ids = std::wstring(HardwareId) + L'\0' + L'\0';
        if (!SetupDiCreateDeviceInfoW(set, L"Display", &GUID_DEVCLASS_DISPLAY, nullptr, nullptr, DICD_GENERATE_ID, &device)
            || !SetupDiSetDeviceRegistryPropertyW(set, &device, SPDRP_HARDWAREID, reinterpret_cast<const BYTE*>(ids.c_str()), static_cast<DWORD>(ids.size() * sizeof(wchar_t)))
            || !SetupDiCallClassInstaller(DIF_REGISTERDEVICE, set, &device))
        {
            result = GetLastError();
        }

        SetupDiDestroyDeviceInfoList(set);
        return result;
    }

    DWORD Install(const std::wstring& folder)
    {
        DWORD result = ChangeCertificate(folder, true);
        if (result != ERROR_SUCCESS)
        {
            return result;
        }

        if (ForEachDevice([](HDEVINFO, SP_DEVINFO_DATA&) {}) == 0)
        {
            result = CreateDevice();
            if (result != ERROR_SUCCESS)
            {
                return result;
            }
        }

        BOOL reboot = FALSE;
        std::wstring inf = folder + L"\\NexusDisplay.inf";
        if (!UpdateDriverForPlugAndPlayDevicesW(nullptr, HardwareId, inf.c_str(), INSTALLFLAG_FORCE, &reboot))
        {
            return GetLastError();
        }

        return ERROR_SUCCESS;
    }

    DWORD Uninstall(const std::wstring& folder)
    {
        ForEachDevice([](HDEVINFO set, SP_DEVINFO_DATA& device)
        {
            BOOL reboot = FALSE;
            DiUninstallDevice(nullptr, set, &device, 0, &reboot);
        });

        BOOL reboot = FALSE;
        std::wstring inf = folder + L"\\NexusDisplay.inf";
        DiUninstallDriverW(nullptr, inf.c_str(), 0, &reboot);
        return ChangeCertificate(folder, false);
    }
}

int wmain(int argc, wchar_t** argv)
{
    if (argc < 3)
    {
        fwprintf(stderr, L"usage: NexusDisplaySetup install|uninstall <folder>\n");
        return ERROR_INVALID_PARAMETER;
    }

    std::wstring folder = argv[2];
    while (!folder.empty() && (folder.back() == L'\\' || folder.back() == L'/'))
    {
        folder.pop_back();
    }

    DWORD result = ERROR_INVALID_PARAMETER;
    if (_wcsicmp(argv[1], L"install") == 0)
    {
        result = Install(folder);
    }
    else if (_wcsicmp(argv[1], L"uninstall") == 0)
    {
        result = Uninstall(folder);
    }

    if (result != ERROR_SUCCESS)
    {
        fwprintf(stderr, L"NexusDisplaySetup %s failed: %lu\n", argv[1], result);
    }

    return static_cast<int>(result);
}
