#include "ByteFormat.hpp"

#include <iomanip>
#include <locale>
#include <sstream>

namespace nexus {

std::string formatBytes(std::uint64_t bytes) {
    if (bytes < 1000) {
        return std::to_string(bytes) + " B";
    }
    std::ostringstream out;
    out.imbue(std::locale::classic());
    const double value = static_cast<double>(bytes);
    if (bytes < 1000000) {
        out << std::fixed << std::setprecision(1) << value / 1e3 << " KB";
    } else if (bytes < 1000000000) {
        out << std::fixed << std::setprecision(1) << value / 1e6 << " MB";
    } else {
        out << std::fixed << std::setprecision(2) << value / 1e9 << " GB";
    }
    return out.str();
}

}
