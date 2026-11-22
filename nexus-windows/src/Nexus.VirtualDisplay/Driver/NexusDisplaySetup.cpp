// NexusDisplaySetup.exe: installs or removes the Nexus Display driver. Nexus runs it elevated, once.
//
//   NexusDisplaySetup install <folder>    sign the package on this PC, create Root\NexusDisplay, install NexusDisplay.inf
//   NexusDisplaySetup uninstall <folder>  remove the device, every Nexus Display driver package and the certificate
//
// The release carries no certificate. Install makes a catalog for NexusDisplay.inf and NexusDisplay.dll, makes a
// self-signed certificate on this PC, signs the catalog, trusts only the public half (Root and TrustedPublisher), and
// deletes the private key at once. No one, not even the person who built Nexus, can sign anything else that this PC
// trusts. Older builds trusted the build computer's own certificate ("CN=Nexus Display Driver"); it is removed too.
//
// Exit code 0 is success. Otherwise it is the Win32 error or HRESULT.

#define NOMINMAX
#include <windows.h>
#include <setupapi.h>
#include <newdev.h>
#include <devguid.h>
#include <wincrypt.h>
#include <ncrypt.h>
#include <mscat.h>
#include <cryptuiapi.h>

#include <cwchar>
#include <fstream>
#include <string>
#include <vector>

namespace
{
    const wchar_t HardwareId[] = L"Root\\NexusDisplay";
    // The certificate made on this PC, and the one older builds brought from the build computer.
    const wchar_t LocalSubject[] = L"CN=Nexus Display Driver (this PC)";
    const wchar_t* const Subjects[] = { L"Nexus Display Driver (this PC)", L"Nexus Display Driver" };

    // Removes every certificate with one of our subjects from Root and TrustedPublisher.
    void RemoveCertificates()
    {
        for (const wchar_t* storeName : { L"Root", L"TrustedPublisher" })
        {
            HCERTSTORE store = CertOpenStore(CERT_STORE_PROV_SYSTEM_W, 0, 0, CERT_SYSTEM_STORE_LOCAL_MACHINE, storeName);
            if (!store)
            {
                continue;
            }

            PCCERT_CONTEXT found = nullptr;
            while ((found = CertEnumCertificatesInStore(store, found)) != nullptr)
            {
                wchar_t name[256] = {};
                CertGetNameStringW(found, CERT_NAME_SIMPLE_DISPLAY_TYPE, 0, nullptr, name, ARRAYSIZE(name));
                for (const wchar_t* subject : Subjects)
                {
                    if (_wcsicmp(name, subject) == 0)
                    {
                        PCCERT_CONTEXT doomed = CertDuplicateCertificateContext(found);
                        CertDeleteCertificateFromStore(doomed);
                        break;
                    }
                }
            }

            CertCloseStore(store, 0);
        }
    }

    // Writes NexusDisplay.cat next to the INF, the way makecat does: SHA-256 hashes of the INF and the dll.
    DWORD MakeCatalog(const std::wstring& folder)
    {
        // The CDF names files relative to the folder, so a non-ASCII path never goes through the ANSI parser.
        if (!SetCurrentDirectoryW(folder.c_str()))
        {
            return GetLastError();
        }

        DeleteFileW(L"NexusDisplay.cat");
        const char cdf[] =
            "[CatalogHeader]\r\n"
            "Name=NexusDisplay.cat\r\n"
            "PublicVersion=0x0000001\r\n"
            "EncodingType=0x00010001\r\n"
            "CatalogVersion=2\r\n"
            "HashAlgorithms=SHA256\r\n"
            "CATATTR1=0x10010001:OSAttr:2:10.0\r\n"
            "[CatalogFiles]\r\n"
            "<hash>NexusDisplay.inf=NexusDisplay.inf\r\n"
            "<hash>NexusDisplay.dll=NexusDisplay.dll\r\n";
        const std::wstring cdfPath = folder + L"\\NexusDisplay.cdf";
        {
            std::ofstream file(cdfPath, std::ios::binary | std::ios::trunc);
            file.write(cdf, sizeof(cdf) - 1);
            if (!file)
            {
                return ERROR_WRITE_FAULT;
            }
        }

        // makecat's own enumerator: it hashes each member with the catalog's algorithm. wintrust.dll exports it, but
        // mscat.h does not declare it.
        using EnumMembers = LPWSTR(WINAPI*)(CRYPTCATCDF*, LPWSTR, PFN_CDF_PARSE_ERROR_CALLBACK, CRYPTCATMEMBER**, BOOL, LPVOID);
        HMODULE wintrust = GetModuleHandleW(L"wintrust.dll");
        auto enumMembers = wintrust
            ? reinterpret_cast<EnumMembers>(GetProcAddress(wintrust, "CryptCATCDFEnumMembersByCDFTagEx"))
            : nullptr;
        if (!enumMembers)
        {
            return ERROR_PROC_NOT_FOUND;
        }

        CRYPTCATCDF* catalog = CryptCATCDFOpen(const_cast<LPWSTR>(cdfPath.c_str()), nullptr);
        if (!catalog)
        {
            DWORD error = GetLastError();
            DeleteFileW(cdfPath.c_str());
            return error ? error : ERROR_INVALID_DATA;
        }

        CRYPTCATMEMBER* member = nullptr;
        LPWSTR tag = nullptr;
        int members = 0;
        while ((tag = enumMembers(catalog, tag, nullptr, &member, TRUE, nullptr)) != nullptr)
        {
            members++;
        }

        BOOL closed = CryptCATCDFClose(catalog);
        DWORD error = closed ? ERROR_SUCCESS : GetLastError();
        DeleteFileW(cdfPath.c_str());
        if (error != ERROR_SUCCESS)
        {
            return error;
        }

        return members == 2 && GetFileAttributesW(L"NexusDisplay.cat") != INVALID_FILE_ATTRIBUTES ? ERROR_SUCCESS : ERROR_FILE_NOT_FOUND;
    }

    // Makes a code-signing certificate on this PC with a fresh key in the software key provider.
    DWORD MakeCertificate(NCRYPT_KEY_HANDLE& key, std::wstring& keyName, PCCERT_CONTEXT& certificate)
    {
        NCRYPT_PROV_HANDLE provider = 0;
        SECURITY_STATUS status = NCryptOpenStorageProvider(&provider, MS_KEY_STORAGE_PROVIDER, 0);
        if (status != ERROR_SUCCESS)
        {
            return static_cast<DWORD>(status);
        }

        GUID guid = {};
        CoCreateGuid(&guid);
        wchar_t guidText[64] = {};
        StringFromGUID2(guid, guidText, ARRAYSIZE(guidText));
        keyName = std::wstring(L"NexusDisplaySetup-") + guidText;

        status = NCryptCreatePersistedKey(provider, &key, BCRYPT_RSA_ALGORITHM, keyName.c_str(), 0, NCRYPT_MACHINE_KEY_FLAG);
        if (status == ERROR_SUCCESS)
        {
            DWORD length = 3072;
            status = NCryptSetProperty(key, NCRYPT_LENGTH_PROPERTY, reinterpret_cast<PBYTE>(&length), sizeof(length), 0);
        }
        if (status == ERROR_SUCCESS)
        {
            status = NCryptFinalizeKey(key, 0);
        }
        NCryptFreeObject(provider);
        if (status != ERROR_SUCCESS)
        {
            return static_cast<DWORD>(status);
        }

        BYTE nameBytes[256] = {};
        DWORD nameSize = sizeof(nameBytes);
        if (!CertStrToNameW(X509_ASN_ENCODING, LocalSubject, CERT_X500_NAME_STR, nullptr, nameBytes, &nameSize, nullptr))
        {
            return GetLastError();
        }
        CERT_NAME_BLOB subject = { nameSize, nameBytes };

        // Code signing only.
        LPSTR usages[] = { const_cast<LPSTR>(szOID_PKIX_KP_CODE_SIGNING) };
        CERT_ENHKEY_USAGE usage = { 1, usages };
        BYTE usageBytes[64] = {};
        DWORD usageSize = sizeof(usageBytes);
        if (!CryptEncodeObject(X509_ASN_ENCODING, szOID_ENHANCED_KEY_USAGE, &usage, usageBytes, &usageSize))
        {
            return GetLastError();
        }
        CERT_EXTENSION extension = { const_cast<LPSTR>(szOID_ENHANCED_KEY_USAGE), FALSE, { usageSize, usageBytes } };
        CERT_EXTENSIONS extensions = { 1, &extension };

        CRYPT_KEY_PROV_INFO keyInfo = {};
        keyInfo.pwszContainerName = const_cast<LPWSTR>(keyName.c_str());
        keyInfo.pwszProvName = const_cast<LPWSTR>(MS_KEY_STORAGE_PROVIDER);
        keyInfo.dwProvType = 0;
        keyInfo.dwFlags = NCRYPT_MACHINE_KEY_FLAG;

        CRYPT_ALGORITHM_IDENTIFIER algorithm = { const_cast<LPSTR>(szOID_RSA_SHA256RSA), {} };
        SYSTEMTIME start = {};
        SYSTEMTIME end = {};
        GetSystemTime(&start);
        end = start;
        end.wYear += 30;
        if (end.wMonth == 2 && end.wDay == 29)
        {
            end.wDay = 28;
        }

        certificate = CertCreateSelfSignCertificate(key, &subject, 0, &keyInfo, &algorithm, &start, &end, &extensions);
        return certificate ? ERROR_SUCCESS : GetLastError();
    }

    // Authenticode, SHA-256, with the certificate's own key. Signing a file that is already signed replaces it.
    DWORD SignFile(const std::wstring& path, PCCERT_CONTEXT certificate)
    {
        CRYPTUI_WIZ_DIGITAL_SIGN_EXTENDED_INFO extended = { sizeof(extended) };
        extended.pszHashAlg = szOID_NIST_sha256;
        CRYPTUI_WIZ_DIGITAL_SIGN_INFO info = { sizeof(info) };
        info.dwSubjectChoice = CRYPTUI_WIZ_DIGITAL_SIGN_SUBJECT_FILE;
        info.pwszFileName = path.c_str();
        info.dwSigningCertChoice = CRYPTUI_WIZ_DIGITAL_SIGN_CERT;
        info.pSigningCertContext = certificate;
        info.dwAdditionalCertChoice = 0;
        info.pSignExtInfo = &extended;
        return CryptUIWizDigitalSign(CRYPTUI_WIZ_NO_UI, nullptr, nullptr, &info, nullptr) ? ERROR_SUCCESS : GetLastError();
    }

    // Trusts the certificate without its private key.
    DWORD TrustPublicHalf(PCCERT_CONTEXT certificate)
    {
        PCCERT_CONTEXT publicOnly = CertCreateCertificateContext(certificate->dwCertEncodingType, certificate->pbCertEncoded, certificate->cbCertEncoded);
        if (!publicOnly)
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

            if (!CertAddCertificateContextToStore(store, publicOnly, CERT_STORE_ADD_REPLACE_EXISTING, nullptr))
            {
                result = GetLastError();
            }

            CertCloseStore(store, 0);
        }

        CertFreeCertificateContext(publicOnly);
        return result;
    }

    // The whole signing step: the dll first, then the catalog that holds its hash. The private key is deleted
    // whatever happens.
    DWORD SignHere(const std::wstring& folder)
    {
        RemoveCertificates();
        NCRYPT_KEY_HANDLE key = 0;
        std::wstring keyName;
        PCCERT_CONTEXT certificate = nullptr;
        DWORD result = MakeCertificate(key, keyName, certificate);
        if (result == ERROR_SUCCESS)
        {
            result = SignFile(folder + L"\\NexusDisplay.dll", certificate);
        }
        if (result == ERROR_SUCCESS)
        {
            result = MakeCatalog(folder);
        }
        if (result == ERROR_SUCCESS)
        {
            result = SignFile(folder + L"\\NexusDisplay.cat", certificate);
        }
        if (result == ERROR_SUCCESS)
        {
            result = TrustPublicHalf(certificate);
        }

        if (certificate)
        {
            CertFreeCertificateContext(certificate);
        }
        if (key)
        {
            // NCryptDeleteKey also frees the handle.
            if (NCryptDeleteKey(key, 0) != ERROR_SUCCESS)
            {
                NCryptFreeObject(key);
            }
        }

        if (result != ERROR_SUCCESS)
        {
            RemoveCertificates();
        }
        return result;
    }

    // Removes Nexus Display packages from the driver store, older builds' ones signed by the build computer's key
    // too. Without `force` the package a device runs stays: Windows refuses to remove it.
    void RemovePackages(bool force)
    {
        wchar_t windows[MAX_PATH] = {};
        if (GetWindowsDirectoryW(windows, ARRAYSIZE(windows)) == 0)
        {
            return;
        }

        const std::wstring infFolder = std::wstring(windows) + L"\\INF\\";
        WIN32_FIND_DATAW found = {};
        HANDLE search = FindFirstFileW((infFolder + L"oem*.inf").c_str(), &found);
        if (search == INVALID_HANDLE_VALUE)
        {
            return;
        }

        std::vector<std::wstring> ours;
        do
        {
            const std::wstring path = infFolder + found.cFileName;
            DWORD size = 0;
            if (!SetupGetInfInformationW(path.c_str(), INFINFO_INF_NAME_IS_ABSOLUTE, nullptr, 0, &size) || size == 0)
            {
                continue;
            }

            std::vector<BYTE> buffer(size);
            auto* info = reinterpret_cast<PSP_INF_INFORMATION>(buffer.data());
            SP_ORIGINAL_FILE_INFO_W original = { sizeof(original) };
            if (SetupGetInfInformationW(path.c_str(), INFINFO_INF_NAME_IS_ABSOLUTE, info, size, nullptr)
                && SetupQueryInfOriginalFileInformationW(info, 0, nullptr, &original)
                && _wcsicmp(original.OriginalInfName, L"NexusDisplay.inf") == 0)
            {
                ours.push_back(found.cFileName);
            }
        } while (FindNextFileW(search, &found));
        FindClose(search);

        for (const std::wstring& name : ours)
        {
            SetupUninstallOEMInfW(name.c_str(), force ? SUOI_FORCEDELETE : 0, nullptr);
        }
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
        DWORD result = SignHere(folder);
        if (result != ERROR_SUCCESS)
        {
            return result;
        }

        // Windows knows a package by its INF. A package already in the store with this INF would be used again with
        // its old catalog, whose certificate SignHere has just stopped trusting. The device keeps running until
        // the update below gives it the new package.
        RemovePackages(true);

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
        RemovePackages(true);
        RemoveCertificates();
        return ERROR_SUCCESS;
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
