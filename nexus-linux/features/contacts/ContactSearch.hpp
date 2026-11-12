#pragma once

#include <string>
#include <utility>
#include <vector>

namespace nexus {

struct Contact {
    std::string id;
    std::string name;
    std::string org;
    // Label and value: "mobile", "+31 20 555 0100".
    std::vector<std::pair<std::string, std::string>> phones;
    std::vector<std::pair<std::string, std::string>> emails;
};

// Contacts whose name, company, number, or email contains every word of the query.
// A word of digits also matches a number written with spaces, brackets, or dashes.
std::vector<Contact> filterContacts(const std::vector<Contact>& items, const std::string& query);

// The line under a contact's name in the list: the company, else the first number, else the first email.
std::string contactSummary(const Contact& contact);

}
