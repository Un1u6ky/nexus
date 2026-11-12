#include "ContactSearch.hpp"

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
    using namespace nexus;
    const std::vector<Contact> all = {
        {"1", "Anna de Vries", "Nexus BV", {{"mobile", "+31 (20) 555-0100"}}, {{"work", "anna@example.com"}}},
        {"2", "Борис Ёлкин", "", {{"home", "8 800 555 35 35"}}, {}},
        {"3", "Carl", "", {}, {{"home", "carl@example.org"}}},
    };
    expect(filterContacts(all, "").size() == 3, "an empty query keeps everyone");
    expect(filterContacts(all, "anna").size() == 1, "a name matches without case");
    expect(filterContacts(all, "ANNA nexus").size() == 1, "every word has to match");
    expect(filterContacts(all, "anna carl").empty(), "two people are not one");
    expect(filterContacts(all, "5550100").front().id == "1", "digits match a number written with spaces and brackets");
    expect(filterContacts(all, "борис").front().id == "2", "a Russian name matches without case");
    expect(filterContacts(all, "ёлкин").front().id == "2", "the letter ё is lowered too");
    expect(filterContacts(all, "example.org").front().id == "3", "an email matches");

    expect(contactSummary(all[0]) == "Nexus BV", "the company comes first");
    expect(contactSummary(all[1]) == "8 800 555 35 35", "then the first number");
    expect(contactSummary(all[2]) == "carl@example.org", "then the first email");
    std::cout << "contacts tests passed\n";
    return 0;
}
