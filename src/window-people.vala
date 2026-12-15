/* Mail.Window — People view: sidebar list, per-person mail, refresh, actions. */

public partial class Mail.Window {
    private void on_people_toggled () {
        this.settings.set_boolean ("show-people", this.people_button.active);
        sync_people_button ();
        if (this.folder_bin.child != this.folder_scrolled && this.folder_bin.child != this.people_box)
            return;

        show_sidebar_list ();
        if (this.people_button.active) {
            open_people_view (ensure_people_all_folder ());
        } else {
            clear_people ();
            restore_folder_selection ();
        }
    }

    private void sync_people_button () {
        this.people_button.tooltip_text = this.people_button.active
            ? _("Show Folders")
            : _("Show People");
    }

    private void show_sidebar_list () {
        this.folder_bin.child = this.people_button.active
            ? (Gtk.Widget) this.people_box
            : (Gtk.Widget) this.folder_scrolled;
    }

    private Folder ensure_people_all_folder () {
        if (this.people_all_folder == null) {
            this.people_all_folder = new Folder () {
                name = _("All People"),
                full_name = Folder.PEOPLE_PATH,
            };
        }
        return this.people_all_folder;
    }

    private Folder person_folder (string address) {
        var folder = this.person_folders.get (address);
        if (folder == null) {
            folder = new Folder () {
                name = PeopleIndex.name_from_key (address) ?? address,
                full_name = Folder.PERSON_PREFIX + address,
            };
            this.person_folders.set (address, folder);
        }
        return folder;
    }

    /* Addresses of one contact are one person: group the mail again once
     * the address book is in. */
    private void on_contacts_changed () {
        if (this.people_source == null)
            return;
        this.people_source = null;
        queue_people_refresh ();
    }

    private void clear_people () {
        if (this.people_refresh_source != 0) {
            Source.remove (this.people_refresh_source);
            this.people_refresh_source = 0;
        }
        this.people_refresh_waits = false;
        this.person_folders.remove_all ();
        this.people_mail.remove_all ();
        this.people_source = null;
        this.people_source_stamp = 0;
        this.people_cache_print = 0;
        this.people_threads = null;
        this.people_all_folder = null;
        this.people_filter.text = "";
        this.people_model.set_filter_text ("");
        this.people_model.clear ();
    }

    private void open_people_view (Folder folder) {
        if (this.selected_account == null)
            return;
        rebuild_people_list ();
        open_folder (folder);
        highlight_selected_person ();
    }

    private void on_people_filter_changed () {
        this.people_model.set_filter_text (this.people_filter.text);
        highlight_selected_person ();
    }

    private void on_person_item_setup (Object object) {
        var item = object as Gtk.ListItem;
        if (item == null)
            return;

        var row = new PersonRow ((get_application () as Application)?.contacts);
        /* Methods, not lambdas. A closure capturing the row (and its gesture)
         * would keep every discarded list row alive. */
        var click = new Gtk.GestureClick () {
            button = Gdk.BUTTON_PRIMARY,
        };
        click.pressed.connect (on_person_primary_pressed);
        row.add_controller (click);
        var context_click = new Gtk.GestureClick () {
            button = Gdk.BUTTON_SECONDARY,
        };
        context_click.pressed.connect (on_person_secondary_pressed);
        row.add_controller (context_click);
        item.child = row;
    }

    private void on_person_item_bind (Object object) {
        var item = object as Gtk.ListItem;
        var row = item != null ? item.child as PersonRow : null;
        var person = item != null ? item.item as Person : null;
        if (row != null && person != null)
            row.bind (person);
    }

    private void on_person_item_unbind (Object object) {
        var item = object as Gtk.ListItem;
        var row = item != null ? item.child as PersonRow : null;
        if (row != null)
            row.unbind ();
    }

    /* A single click opens the person, like a row of the folder list; the
     * keyboard opens with Enter through the list's activate. */
    private void on_person_primary_pressed (Gtk.GestureClick click, int n_press, double x, double y) {
        unowned PersonRow? row = click.widget as PersonRow;
        if (row == null || n_press != 1)
            return;
        /* Opening may rebuild the list and recycle the row. The extra ref
         * lasts until return. */
        row.ref ();
        var person = row.person;
        if (person != null)
            open_folder (person.folder);
        row.unref ();
    }

    private void on_person_secondary_pressed (Gtk.GestureClick click, int n_press, double x, double y) {
        unowned PersonRow? row = click.widget as PersonRow;
        if (row == null)
            return;
        row.ref ();
        click.set_state (Gtk.EventSequenceState.CLAIMED);
        popup_person_menu (row, x, y);
        row.unref ();
    }

    private void on_person_activated (uint position) {
        var person = this.people_model.selection.get_item (position) as Person;
        /* A double click comes here after its first press opened the person. */
        if (person != null && person.folder != this.selected_folder)
            open_folder (person.folder);
    }

    private void highlight_selected_person () {
        var folder = this.selected_folder;
        Person? person = null;
        if (folder != null && folder.is_people_view) {
            var address = folder.person_address;
            person = address != null ? this.people_model.lookup (address) : this.people_model.all;
        }
        this.people_model.select (person);
    }

    private bool people_sync_busy () {
        return this.startup_sync_active || this.scheduled_sync_active
            || this.folder_sync_active || this.camel_align_busy;
    }

    /* Header lists change in bursts during sync; rebuild once they settle.
     * While a sync runs, a big first sync would otherwise rebuild every
     * 300 ms on the main loop: wait longer, at least twenty times what the
     * last refresh took, and catch up as soon as the sync is done. */
    private void queue_people_refresh () {
        if (!this.people_button.active || this.people_refresh_source != 0)
            return;
        uint delay = 300;
        this.people_refresh_waits = people_sync_busy ();
        if (this.people_refresh_waits)
            delay = (uint) (this.people_refresh_cost / 1000 * 20).clamp (3000, 15000);
        start_people_refresh (delay);
    }

    /* New mail shows in People about as soon as in its folder, even while
     * the sync that brought it goes on; the wait above is for header walks. */
    private void people_mail_arrived () {
        if (!this.people_button.active)
            return;
        if (this.people_refresh_source != 0 && !this.people_refresh_waits)
            return;
        var delay = PeopleIndex.arrival_delay_ms (
            Utils.sync_tick () - this.people_refresh_ended,
            this.people_refresh_cost
        );
        if (this.people_refresh_source != 0)
            Source.remove (this.people_refresh_source);
        this.people_refresh_source = 0;
        this.people_refresh_waits = false;
        start_people_refresh (delay);
    }

    private void start_people_refresh (uint delay) {
        this.people_refresh_source = Timeout.add (delay, () => {
            this.people_refresh_source = 0;
            this.people_refresh_waits = false;
            var t0 = Utils.sync_tick ();
            refresh_people ();
            this.people_refresh_ended = Utils.sync_tick ();
            this.people_refresh_cost = this.people_refresh_ended - t0;
            return Source.REMOVE;
        });
    }

    private void people_sync_settled () {
        if (this.people_refresh_source == 0 || !this.people_refresh_waits || people_sync_busy ())
            return;
        Source.remove (this.people_refresh_source);
        this.people_refresh_source = 0;
        queue_people_refresh ();
    }

    private void refresh_people () {
        var changed = rebuild_people_list ();
        var folder = this.selected_folder;
        if (folder == null || !folder.is_people_view || this.search_text.length > 0)
            return;
        /* Rows follow flag changes on their own; like a folder, the list
         * is only replaced when mail came or went, or the unread filter
         * has to drop what was just read. */
        if (changed || this.unread_only)
            show_people_messages (true);
        else
            update_folder_heading (folder, this.message_store.get_n_items ());
    }

    /* Where deleting or reporting spam moves mail from the People view. */
    private HashTable<string, uint8> people_hidden_folders () {
        var hidden = new HashTable<string, uint8> (str_hash, str_equal);
        var folders = folders_from_tree (false);
        for (uint i = 0; i < folders.length; i++) {
            if (folders[i].kind == FolderKind.TRASH || folders[i].kind == FolderKind.JUNK)
                hidden.set (folders[i].full_name, 1);
        }
        return hidden;
    }

    /* Mail the People view looks at: every folder except junk, trash, drafts
     * and the outbox, each message once even when Gmail labels repeat it. */
    private GenericArray<Message> collect_people_source () {
        var result = new GenericArray<Message> ();
        var account = this.selected_account;
        if (account == null)
            return result;

        var seen_ids = new HashTable<uint64?, uint8> (int64_hash, int64_equal);
        var folders = folders_from_tree (false);
        for (uint i = 0; i < folders.length; i++) {
            var folder = folders[i];
            switch (folder.kind) {
                case FolderKind.JUNK:
                case FolderKind.TRASH:
                case FolderKind.DRAFTS:
                case FolderKind.OUTBOX:
                    continue;
                default:
                    break;
            }
            if (folder.is_gmail_namespace)
                continue;
            var cached = this.message_cache.get (message_cache_key (account, folder));
            if (cached == null)
                continue;
            for (uint j = 0; j < cached.length; j++) {
                var message = cached[j];
                if (message.is_placeholder
                    || this.hidden_uids.contains (hide_key (account, folder, message.uid)))
                    continue;
                if (message.msgid_hash != 0) {
                    if (seen_ids.contains (message.msgid_hash))
                        continue;
                    seen_ids.set (message.msgid_hash, 1);
                }
                /* Only Camel and the header cache hand over addresses; IMAP and
                 * Graph rows have raw headers, which give the same. */
                Utils.fill_people_addresses (message);
                result.add (message);
            }
        }
        return result;
    }

    private const int64 PEOPLE_FULL_PASS_US = 30 * 1000000;

    /* Changes when a header cache the People view reads is replaced, grows
     * or shrinks, is edited in place, or mail is hidden or shown again. One
     * step per folder, not per message. */
    private uint people_cache_fingerprint (Account account) {
        uint print = this.people_cache_edits * 31 + this.hidden_uids.size ();
        var folders = folders_from_tree (false);
        for (uint i = 0; i < folders.length; i++) {
            var cached = this.message_cache.get (message_cache_key (account, folders[i]));
            print = print * 31 + direct_hash (folders[i]);
            print = print * 31 + direct_hash (cached);
            print = print * 31 + (cached != null ? cached.length : 0);
        }
        return print;
    }

    /* Rebuilds the people and each one's share of the mail. Returns whether
     * the mail behind the view changed, not only its flags. */
    private bool rebuild_people_list () {
        var account = this.selected_account;
        if (!this.people_button.active || account == null)
            return false;
        if (this.people_preloading && this.people_source == null) {
            restore_saved_people (account);
            return false;
        }

        var t0 = Utils.sync_tick ();
        /* Most rebuilds follow flag changes. Unless a header cache was
         * replaced or edited, the mail is the same and only needs a recount;
         * a full pass now and then covers an edit nobody counted. */
        var print = people_cache_fingerprint (account);
        var collect = this.people_source == null
            || print != this.people_cache_print
            || t0 - this.people_collected_at > PEOPLE_FULL_PASS_US;
        var changed = false;
        if (collect) {
            var collected = collect_people_source ();
            var stamp = PeopleIndex.mail_stamp (collected);
            changed = this.people_source == null || stamp != this.people_source_stamp;
            this.people_source = collected;
            this.people_source_stamp = stamp;
            this.people_cache_print = print;
            this.people_collected_at = t0;
        }
        var messages = this.people_source;

        var index = people_index (account);
        var t1 = Utils.sync_tick ();
        if (changed)
            group_people_mail (index, messages);

        /* Flags change far more often than the mail itself: recount from
         * each person's share instead of grouping again. */
        var t2 = Utils.sync_tick ();
        count_unread (ensure_people_all_folder (), messages, index);
        this.people_model.ensure_all (ensure_people_all_folder ());
        foreach (var entry in this.people_mail.get_keys ()) {
            var person = this.people_model.lookup (entry);
            if (person != null)
                count_unread (person.folder, this.people_mail.get (entry), index);
        }
        if (changed)
            save_people (account);
        highlight_selected_person ();
        Utils.sync_log ("people rebuild %u messages, %u people%s %s (%s, group %s, count %s)".printf (
            messages.length,
            this.people_model.size,
            changed ? "" : " (flags only)",
            Utils.sync_ms (t0),
            collect ? "collect " + ms_between (t0, t1) : "unchanged " + ms_between (t0, t1),
            ms_between (t1, t2),
            Utils.sync_ms (t2)
        ));
        return changed;
    }

    private PeopleIndex people_index (Account account) {
        var contacts = (get_application () as Application)?.contacts;
        var identity = this.mail_session != null ? this.mail_session.get_identity (account) : null;
        string[] own = {};
        if (identity != null) {
            own += identity.address;
            foreach (var alias in identity.aliases)
                own += alias;
        }
        return new PeopleIndex (account, own, contacts);
    }

    private static string saved_people_path (Account account) {
        return Path.build_filename (
            Environment.get_user_cache_dir (),
            "letter",
            "people",
            /* "-2": lists saved before names were tied to addresses
             * may hold borrowed names. */
            Checksum.compute_for_string (ChecksumType.SHA1, account.source_uid ?? account.uid) + "-2"
        );
    }

    private static string people_field (string text) {
        return text.replace ("\t", " ").replace ("\n", " ");
    }

    /* One line per person: address, latest date, unread, total, name. The
     * All People counts come first, under the address "*". */
    private void save_people (Account account) {
        var all = ensure_people_all_folder ();
        var text = new StringBuilder ();
        text.append ("*\t0\t%d\t%d\t\n".printf (all.unread, all.total));
        foreach (var address in this.people_mail.get_keys ()) {
            var person = this.people_model.lookup (address);
            if (person == null)
                continue;
            text.append ("%s\t%s\t%d\t%d\t%s\n".printf (
                people_field (address),
                person.latest.to_string (),
                person.folder.unread,
                person.folder.total,
                people_field (person.name)
            ));
        }
        var path = saved_people_path (account);
        try {
            DirUtils.create_with_parents (Path.get_dirname (path), 0700);
            FileUtils.set_contents (path, text.str);
        } catch (Error e) {
            debug ("Could not save people: %s", e.message);
        }
    }

    /* Shows the people saved by the last rebuild, so the list is there at
     * once; the first rebuild after the caches are loaded updates it. */
    private void restore_saved_people (Account account) {
        if (this.people_model.size > 0)
            return;
        var t0 = Utils.sync_tick ();
        string contents;
        try {
            if (!FileUtils.get_contents (saved_people_path (account), out contents))
                return;
        } catch (Error e) {
            return;
        }

        var all = ensure_people_all_folder ();
        var present = new HashTable<string, Person> (str_hash, str_equal);
        foreach (var line in contents.split ("\n")) {
            var fields = line.split ("\t", 5);
            if (fields.length < 5 || fields[0].length == 0)
                continue;
            if (fields[0] == "*") {
                all.unread = int.parse (fields[2]);
                all.total = int.parse (fields[3]);
                continue;
            }
            var person = new Person (fields[0], person_folder (fields[0]));
            person.begin_update ();
            person.pending_latest = int64.parse (fields[1]);
            person.pending_name = fields[4];
            person.folder.unread = int.parse (fields[2]);
            person.folder.total = int.parse (fields[3]);
            present.set (person.address, person);
        }
        this.people_model.ensure_all (all);
        this.people_model.update (present);
        highlight_selected_person ();
        Utils.sync_log ("people restored %u saved %s".printf (present.size (), Utils.sync_ms (t0)));
    }

    /* Splits the mail between the people it was exchanged with and updates
     * the people in place, so only rows whose person changed are redrawn and
     * the list keeps its scroll position. */
    private void group_people_mail (PeopleIndex index, GenericArray<Message> messages) {
        for (uint i = 0; i < messages.length; i++)
            index.learn (messages[i]);

        var present = new HashTable<string, Person> (str_hash, str_equal);
        var mail = new HashTable<string, GenericArray<Message>> (str_hash, str_equal);
        for (uint i = 0; i < messages.length; i++) {
            var message = messages[i];
            var outgoing = index.is_outgoing (message);
            var counterparts = index.counterparts (message);
            for (uint j = 0; j < counterparts.length; j++) {
                var address = counterparts[j];
                var person = present.get (address);
                if (person == null) {
                    person = this.people_model.lookup (address)
                        ?? new Person (address, person_folder (address));
                    person.begin_update ();
                    present.set (address, person);
                    mail.set (address, new GenericArray<Message> ());
                }
                mail.get (address).add (message);
                if (message.date > person.pending_latest)
                    person.pending_latest = message.date;
                var name = index.name_for (message, address, outgoing);
                if (name != null)
                    person.offer_name (name, message.date, !outgoing);
            }
        }
        this.people_mail = mail;
        this.people_model.update (present);
    }

    private static void count_unread (Folder folder, GenericArray<Message> messages, PeopleIndex index) {
        int unread = 0;
        for (uint i = 0; i < messages.length; i++) {
            if (!messages[i].seen && !index.is_outgoing (messages[i]))
                unread++;
        }
        /* Only a real change notifies the row that shows the folder. */
        if (folder.total != (int) messages.length)
            folder.total = (int) messages.length;
        if (folder.unread != unread)
            folder.unread = unread;
    }

    private static string ms_between (int64 start, int64 end) {
        return "%.0f ms".printf ((end - start) / 1000.0);
    }

    /* The selected People view's mail, newest first, from the last rebuild
     * instead of another pass over every folder. */
    private GenericArray<Message> people_view_messages (Folder folder) {
        if (this.people_source == null)
            rebuild_people_list ();
        var address = folder.person_address;
        var source = address != null ? this.people_mail.get (address) : this.people_source;
        /* Mail moved to Trash or Junk since the last rebuild leaves the
         * view at once, in the conversation and the message list alike. */
        var hidden = people_hidden_folders ();
        var messages = new GenericArray<Message> ();
        if (source != null) {
            for (uint i = 0; i < source.length; i++) {
                if (!hidden.contains (source[i].folder_full_name ?? ""))
                    messages.add (source[i]);
            }
        }
        sort_messages_by_date (messages);
        return messages;
    }

    /* related_thread_messages () for the People view: the same walk, but
     * indexed once and kept until the headers behind it change, instead of
     * two passes over every folder on each switch. */
    private GenericArray<Message> people_related_messages (Account account, GenericArray<Message> hits) {
        var folders = folders_from_tree ();
        var scanned = new GenericArray<Folder> ();
        var in_ram = new GenericArray<GenericArray<Message>?> ();
        uint stamp = direct_hash (account);
        for (uint i = 0; i < folders.length; i++) {
            var folder = folders[i];
            if (folder.kind == FolderKind.JUNK || folder.kind == FolderKind.TRASH
                || folder.is_virtual_view)
                continue;
            /* The lists headers_for_folder_scan () would hand the walk. */
            GenericArray<Message>? cached = this.message_cache.get (message_cache_key (account, folder));
            if (cached != null && cached.length == 0)
                cached = null;
            scanned.add (folder);
            in_ram.add (cached);
            stamp = stamp * 31 + direct_hash (folder);
            stamp = stamp * 31 + str_hash (folder.full_name);
            if (cached == null) {
                /* Disk lists change only through save_header_list_cache (),
                 * which counts its writes, or when the account is reset. */
                var path = MailSession.header_list_cache_file (
                    account.source_uid ?? account.uid,
                    folder.full_name
                );
                stamp = stamp * 31 + (FileUtils.test (path, FileTest.IS_REGULAR) ? 2 : 1);
                if (header_list_cache_writes != null)
                    stamp = stamp * 31 + header_list_cache_writes.get (path);
                continue;
            }
            /* Moves and appends rename messages in place: a new UID or
             * folder name is a new string. */
            stamp = stamp * 31 + direct_hash (cached) + cached.length;
            for (uint j = 0; j < cached.length; j++) {
                var message = cached[j];
                stamp = stamp * 31 + direct_hash (message);
                stamp = stamp * 31 + direct_hash ((void*) message.uid);
                stamp = stamp * 31 + direct_hash ((void*) message.folder_full_name);
            }
        }

        if (this.people_threads == null || stamp != this.people_threads_stamp) {
            var t0 = Utils.sync_tick ();
            var lists = new GenericArray<GenericArray<Message>> ();
            for (uint i = 0; i < scanned.length; i++) {
                var list = in_ram[i] ?? load_header_list_cache (account, scanned[i]);
                if (list != null)
                    lists.add (list);
            }
            this.people_threads = new ThreadIndex (lists);
            this.people_threads_stamp = stamp;
            Utils.sync_log ("people threads indexed %u messages %s".printf (
                this.people_threads.length,
                Utils.sync_ms (t0)
            ));
        }
        return this.people_threads.expand (hits);
    }

    private void show_people_messages (bool keep_scroll = false) {
        var account = this.selected_account;
        var folder = this.selected_folder;
        if (account == null || folder == null || !folder.is_people_view)
            return;

        var t0 = Utils.sync_tick ();
        var messages = people_view_messages (folder);
        for (uint i = 0; i < messages.length; i++)
            messages[i].show_folder = true;

        if (messages.length == 0) {
            this.message_store.remove_all ();
            if (this.people_preloading) {
                show_conversation_placeholder (_("Loading Mail…"), "");
            } else {
                show_conversation_placeholder (
                    _("No Mail"),
                    _("Mail you exchange shows up here once its folders are loaded.")
                );
            }
            update_folder_heading (folder, 0);
            return;
        }

        GenericArray<Conversation> conversations;
        var related_ms = "-";
        var t_group = Utils.sync_tick ();
        if (this.conversation_view) {
            /* Mail moved to Trash from this view leaves its conversations. */
            var hidden = people_hidden_folders ();
            var related = people_related_messages (account, messages);
            related_ms = Utils.sync_ms (t_group);
            t_group = Utils.sync_tick ();
            conversations = Conversation.group (messages, related);
            for (uint i = 0; i < conversations.length; i++) {
                conversations[i].list_folder = null;
                conversations[i].hidden_folders = hidden;
                for (uint j = 0; j < conversations[i].messages.length; j++)
                    conversations[i].messages[j].show_folder = true;
                conversations[i].refresh ();
            }
        } else {
            conversations = Conversation.as_singles (messages);
        }
        var group_ms = Utils.sync_ms (t_group);

        var t_list = Utils.sync_tick ();
        var listed = listed_conversations (conversations);
        update_folder_heading (folder, listed.length);
        if (listed.length == 0) {
            this.message_store.remove_all ();
            show_conversation_placeholder (
                _("No Unread Mail"),
                _("Turn off the unread filter to see the rest of this view.")
            );
            return;
        }

        show_conversation_list (listed, keep_scroll);
        Utils.sync_log ("people show “%s” %u messages, %u listed %s (related %s, group %s, list %s)".printf (
            folder.name,
            messages.length,
            listed.length,
            Utils.sync_ms (t0),
            related_ms,
            group_ms,
            Utils.sync_ms (t_list)
        ));
    }

    private void popup_person_menu (PersonRow row, double x, double y) {
        var person = row.person;
        if (person == null || !person.has_email)
            return;

        var group = new SimpleActionGroup ();
        var write = new SimpleAction ("write-to-person", null);
        write.activate.connect (() => {
            on_compose_to (new Recipient () {
                name = person.name,
                email = person.address,
            });
        });
        group.add_action (write);
        var copy = new SimpleAction ("copy-person-address", null);
        copy.activate.connect (() => {
            get_clipboard ().set_text (person.address);
            show_toast (_("Address copied"));
        });
        group.add_action (copy);
        var trash = new SimpleAction ("trash-person-mail", null);
        trash.set_enabled (this.people_mail.contains (person.address)
            && find_folder_kind (FolderKind.TRASH) != null);
        trash.activate.connect (() => confirm_trash_person_mail.begin (person));
        group.add_action (trash);

        var menu = new Menu ();
        var section = new Menu ();
        section.append (_("Write Email"), "ctx.write-to-person");
        section.append (_("Copy Address"), "ctx.copy-person-address");
        menu.append_section (null, section);
        var delete_section = new Menu ();
        delete_section.append (_("Move All Messages to Trash"), "ctx.trash-person-mail");
        menu.append_section (null, delete_section);
        popup_context_menu (row, menu, group, x, y);
    }

    /* Everything the person's view lists: their mail and yours to them. */
    private async void confirm_trash_person_mail (Person person) {
        var trash = find_folder_kind (FolderKind.TRASH);
        var listed = this.people_mail.get (person.address);
        if (trash == null || listed == null || listed.length == 0)
            return;
        /* The list is replaced while the dialog is open; keep this one. */
        var messages = new GenericArray<Message> ();
        for (uint i = 0; i < listed.length; i++)
            messages.add (listed[i]);

        var dialog = new Adw.AlertDialog (
            ngettext (
                "Move %u message with %s to Trash?",
                "Move all %u messages with %s to Trash?",
                messages.length
            ).printf (messages.length, person.display_name),
            _("This includes the mail you sent to them.")
        );
        dialog.add_response ("cancel", _("Cancel"));
        dialog.add_response ("trash", _("Move to Trash"));
        dialog.set_response_appearance ("trash", Adw.ResponseAppearance.DESTRUCTIVE);
        dialog.default_response = "cancel";
        dialog.close_response = "cancel";
        if ((yield dialog.choose (this, null)) != "trash")
            return;

        if (this.selected_folder == person.folder)
            drop_conversations (new GenericArray<Conversation> ());
        transfer_messages (messages, trash, false, false, false);
    }

}
