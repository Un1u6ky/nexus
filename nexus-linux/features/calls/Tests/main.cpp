#include "PhoneNumber.hpp"

#include <cstdlib>
#include <iostream>

namespace {

void expect(bool value, const char* what) {
    if (!value) {
        std::cerr << "FAILED: " << what << "\n";
        std::exit(1);
    }
}

}

int main() {
    using nexus::cleanPhoneNumber;
    expect(cleanPhoneNumber("+31 (20) 555-0100") == "+31 (20) 555-0100", "a written number stays");
    expect(cleanPhoneNumber("tel:+31205550100") == "+31205550100", "the tel: prefix goes");
    expect(cleanPhoneNumber("TEL://112") == "112", "the prefix is compared without case");
    expect(cleanPhoneNumber("sms:+3120?body=hi") == "+3120", "the query goes");
    expect(cleanPhoneNumber("tel:%2B31%2020") == "+31 20", "percent escapes are read");
    expect(cleanPhoneNumber("call 555 now") == "555", "letters go");
    expect(!cleanPhoneNumber("abc"), "no digit, no number");
    expect(!cleanPhoneNumber(""), "nothing is no number");
    expect(!cleanPhoneNumber(std::string(70, '1')), "longer than 64 is refused");
    std::cout << "calls tests passed\n";
    return 0;
}
