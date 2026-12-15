/* The People view gets its addresses from raw headers for every backend,
 * not only from Camel. These rows are shaped like the ones the IMAP and
 * Graph engines produce: display names in from/to, raw headers beside. */

using Mail;

Message imap_row (string from_header, string? to_header, bool outgoing = false) {
    return new Message () {
        uid = "42",
        from = Utils.display_address (from_header),
        from_header = from_header,
        to = Utils.display_address_list (to_header ?? ""),
        to_header = to_header,
        outgoing = outgoing,
    };
}

void test_sender_from_raw_header () {
    var message = imap_row ("Ada Lovelace <Ada@Example.ORG>", "Me <me@example.com>");
    assert (message.from_address == null);
    Utils.fill_people_addresses (message);
    assert (message.from_address == "ada@example.org");
}

void test_recipients_from_to_and_cc () {
    var message = imap_row (
        "me@example.com",
        "\"Lovelace, Ada\" <ada@example.org>, Bob <bob@example.net>",
        true
    );
    message.cc_header = "Carol <carol@example.net>";
    Utils.fill_people_addresses (message);
    assert (message.recipient_addresses == "ada@example.org,bob@example.net,carol@example.net");
}

void test_graph_row_without_cc () {
    var message = new Message () {
        uid = "AAMk",
        from = "Ada",
        from_header = "Ada <ada@example.org>",
        to = "Me",
        to_header = "Me <me@example.com>",
    };
    Utils.fill_people_addresses (message);
    assert (message.from_address == "ada@example.org");
    assert (message.recipient_addresses == "me@example.com");
}

void test_existing_addresses_win () {
    var message = imap_row ("Ada <ada@example.org>", "me@example.com");
    message.from_address = "kept@example.org";
    message.recipient_addresses = "kept@example.com";
    Utils.fill_people_addresses (message);
    assert (message.from_address == "kept@example.org");
    assert (message.recipient_addresses == "kept@example.com");
}

void test_no_headers_stays_empty () {
    var message = new Message () { uid = "1", from = "Unknown sender", to = "" };
    Utils.fill_people_addresses (message);
    assert (message.from_address == null);
    assert (message.recipient_addresses == null);

    var odd = imap_row ("Unknown sender", null);
    Utils.fill_people_addresses (odd);
    assert (odd.from_address == "");
}

void test_people_group_imap_rows () {
    var people = new PeopleIndex (new Account () { email = "me@example.com" });
    var incoming = imap_row ("Ada <ada@example.org>", "Me <me@example.com>");
    var outgoing = imap_row ("Me <me@example.com>", "Ada <ada@example.org>", true);
    Utils.fill_people_addresses (incoming);
    Utils.fill_people_addresses (outgoing);
    people.learn (outgoing);
    people.learn (incoming);
    var a = people.counterparts (incoming);
    var b = people.counterparts (outgoing);
    assert (a.length == 1 && b.length == 1);
    assert (a[0] == "ada@example.org");
    assert (b[0] == "ada@example.org");
}

int main (string[] args) {
    Test.init (ref args);
    ensure_camel_types ();
    Test.add_func ("/people-addresses/sender", test_sender_from_raw_header);
    Test.add_func ("/people-addresses/recipients", test_recipients_from_to_and_cc);
    Test.add_func ("/people-addresses/graph", test_graph_row_without_cc);
    Test.add_func ("/people-addresses/existing", test_existing_addresses_win);
    Test.add_func ("/people-addresses/empty", test_no_headers_stays_empty);
    Test.add_func ("/people-addresses/group", test_people_group_imap_rows);
    return Test.run ();
}
