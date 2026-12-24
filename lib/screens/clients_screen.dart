import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:file_picker/file_picker.dart';
import 'package:image_picker/image_picker.dart';

import '../design/apple_kit.dart';
import '../design/neon_tokens.dart';
import '../design/neon_widgets.dart'
    show NeonEmptyState, NeonErrorState, NeonLoader, NeonPill, NeonScaffold;
import '../features/assistant/widgets/action_cards.dart'
    show shareDocumentFile;
import '../models/client.dart';
import '../models/user_document.dart';
import '../services/api_service.dart';
import 'business_card_flow.dart';
import '../services/document_events.dart';
import '../services/persona.dart';
import '../services/patient_search.dart';
import '../ai/listen.dart' show SpeechToTextRecognizer;
import '../widgets/document_tile.dart';
import '../services/app_feedback.dart';
import '../design/motion.dart';
import '../widgets/neon_cards.dart';
import 'clinic/clinic_sheets.dart';
import 'clinic/consult_note_screen.dart';
import 'clinic/prescription_screen.dart';
import 'pro/cases_screen.dart';
import 'pro/invoices_screen.dart';
import 'pro/legal_draft_screen.dart';
import 'package:myassistant/models/clinic.dart' show rupees;

/// PROFESSIONAL MODE — the case-file workspace.
///
/// A doctor, lawyer, CA… keeps one file per person: profile, dated case
/// notes and linked documents. Everything here is also reachable by
/// voice — "give me the details about patient Ramesh" speaks this exact
/// data and pops the documents on screen.
class ClientsScreen extends StatefulWidget {
  const ClientsScreen({super.key});

  @override
  State<ClientsScreen> createState() => _ClientsScreenState();
}

class _ClientsScreenState extends State<ClientsScreen> {
  List<Client>? _clients; // null = loading
  String? _error;
  String _query = '';
  final _search = TextEditingController();

  // VOICE SEARCH (owner, 2026-11-22): the mic in the search bar. Say a
  // name ("Ramesh's reports") or a detail ("diabetic"); the words fill the
  // bar, and a single match opens that patient's file straight away.
  final _speech = SpeechToTextRecognizer();
  bool _listening = false;
  bool _heard = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    if (_listening) _speech.cancel();
    _search.dispose();
    super.dispose();
  }

  void _setQuery(String q) {
    _search.value = TextEditingValue(
        text: q, selection: TextSelection.collapsed(offset: q.length));
    setState(() => _query = q);
  }

  Future<void> _mic() async {
    HapticFeedback.mediumImpact();
    if (_listening) {
      await _speech.stop();
      return;
    }
    final ok = await _speech.initialize(
      onStatus: (s) {
        if ((s == 'done' || s == 'notListening') && mounted && _listening && !_heard) {
          setState(() => _listening = false);
        }
      },
      onError: (e, permanent) {
        if (!mounted) return;
        setState(() => _listening = false);
        if (permanent) {
          AppFeedback.show(e.contains('permission')
              ? 'Microphone access is required to search by voice.'
              : 'Voice search is unavailable at the moment. Please type instead.');
        }
      },
    );
    if (!mounted) return;
    if (!ok) {
      AppFeedback.show('Voice search is unavailable on this device. Please type instead.');
      return;
    }
    setState(() {
      _listening = true;
      _heard = false;
    });
    await _speech.listen(
      onDevice: false,
      listenFor: const Duration(seconds: 15),
      pauseFor: const Duration(seconds: 2),
      onResult: (words, isFinal) {
        if (!mounted) return;
        if (!isFinal) {
          if (words.isNotEmpty) _setQuery(words);
          return;
        }
        _heard = true;
        setState(() => _listening = false);
        final q = spokenPatientQuery(words);
        _setQuery(q.isEmpty ? words.trim() : q);
        final hits = _filtered;
        if (words.trim().isNotEmpty && hits.length == 1) {
          HapticFeedback.selectionClick();
          _open(hits.first);
        }
      },
    );
  }

  Future<void> _open(Client c) async {
    await Navigator.of(context).push(MaterialPageRoute(
        builder: (_) => ClientDetailScreen(clientId: c.id)));
    _load(); // notes/docs may have changed the ordering
  }

  Future<void> _load() async {
    try {
      final rows = await ApiService.fetchClients();
      if (mounted) setState(() => _clients = rows);
    } catch (_) {
      if (mounted) {
        setState(() => _error = "Unable to load your clients.");
      }
    }
  }

  List<Client> get _filtered {
    final all = _clients ?? const [];
    return searchPatients(_query.trim(), all);
  }

  Future<void> _addClient() async {
    // The theme's sheet (2026-09-30): lit rim, night scrim, handle.
    final created = await showAppSheet<Client>(
      context: context,
      isScrollControlled: true,
      builder: (_) => const _EditClientSheet(),
    );
    if (created != null && mounted) {
      setState(() => _clients = [created, ...?_clients]);
    }
  }

  @override
  Widget build(BuildContext context) {
    // Under the night sky, with the theme's lit FAB (2026-09-30).
    return NeonScaffold(
      appBar: appleAppBar(context, Persona.isDoctor ? 'Patients' : 'Clients & Patients', actions: [
        IconButton(
          tooltip: 'Scan a Business Card',
          icon: const Icon(Icons.contact_mail_rounded),
          onPressed: () async {
            await BusinessCardFlow.scan(context);
          },
        ),
      ]),
      // One "Add" on an empty screen: the empty state's (2026-09-30).
      floatingActionButton: (_clients?.isEmpty ?? true)
          ? null
          : FloatingActionButton.extended(
              onPressed: _addClient,
              icon: const Icon(Icons.person_add_alt_1_rounded),
              label: const Text('Add'),
            ),
      body: SafeArea(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 4),
              child: AppleSearchField(
                controller: _search,
                hint: _listening
                    ? 'Listening…'
                    : 'Search by name, summary or tag',
                onChanged: (v) => setState(() => _query = v),
                trailing: _MicButton(listening: _listening, onTap: _mic),
              ),
            ),
            Expanded(child: StateSwitch.of(_body())),
          ],
        ),
      ),
    );
  }

  Widget _body() {
    if (_error != null) {
      return NeonErrorState(
          message: _error!,
          onRetry: () {
            setState(() {
              _error = null;
              _clients = null;
            });
            _load();
          });
    }
    if (_clients == null) return const NeonLoader.page();
    final rows = _filtered;
    if (rows.isEmpty) {
      return NeonEmptyState(
        icon: Icons.folder_shared_rounded,
        title: _query.isEmpty
            ? (Persona.isDoctor ? 'No patient records yet' : 'No clients yet')
            : 'No matches found',
        body: _query.isEmpty
            ? 'Add a patient or client to keep their documents and notes '
                'in one place, separate from your own documents.'
            : 'No records match "$_query".',
        actionLabel: _query.isEmpty ? 'New Case File' : null,
        actionIcon: Icons.person_add_alt_1_rounded,
        onAction: _query.isEmpty ? _addClient : null,
      );
    }
    return RefreshIndicator(
      color: Neon.violet,
      onRefresh: _load,
      child: ListView(
        physics: const AlwaysScrollableScrollPhysics(),
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 96),
        children: [
          GroupedCard(
            dividerInset: 60,
            children: [for (final c in rows) _clientRow(c)],
          ),
        ],
      ),
    );
  }

  Widget _clientRow(Client c) {
    return AppleRow(
      // A lit initial (2026-09-30): the brand's glass and rim.
      leading: Container(
        width: 30,
        height: 30,
        alignment: Alignment.center,
        decoration: BoxDecoration(
          shape: BoxShape.circle,
          color: NeonTone.brand.fill,
          border: Border.all(color: Neon.violet.withValues(alpha: 0.6)),
        ),
        child: Text(
          c.name.isNotEmpty ? c.name[0].toUpperCase() : '?',
          style: NeonType.manrope(NeonType.body, FontWeight.w700)
              .copyWith(color: NeonTone.brand.ink),
        ),
      ),
      title: c.name,
      subtitle: c.summary.isNotEmpty ? c.summary : _kindLabel(c.kind),
      onTap: () => _open(c),
    );
  }
}

/// The search bar's mic: brand pink, glowing and pulsing while it listens.
class _MicButton extends StatelessWidget {
  const _MicButton({required this.listening, required this.onTap});
  final bool listening;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.all(4),
      child: Tooltip(
        message: listening ? 'Stop Listening' : 'Search by Voice',
        child: Material(
          color: listening ? Neon.violet : NeonTone.brand.fill,
          shape: const CircleBorder(),
          clipBehavior: Clip.antiAlias,
          child: InkWell(
            onTap: onTap,
            child: AnimatedContainer(
              duration: const Duration(milliseconds: 220),
              width: 36,
              height: 36,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                boxShadow: listening
                    ? [BoxShadow(color: Neon.violet.withValues(alpha: 0.55), blurRadius: 14)]
                    : const [],
              ),
              child: Icon(
                listening ? Icons.graphic_eq_rounded : Icons.mic_rounded,
                size: 20,
                color: listening ? Colors.white : NeonTone.brand.ink,
              ),
            ),
          ),
        ),
      ),
    );
  }
}

String _kindLabel(String kind) {
  switch (kind) {
    case 'patient':
      return 'Patient';
    case 'student':
      return 'Student';
    case 'customer':
      return 'Customer';
    case 'client':
      return 'Client';
    default:
      return 'Contact';
  }
}

/* ====================================================================== */
/* Detail — the case file                                                  */
/* ====================================================================== */

class ClientDetailScreen extends StatefulWidget {
  final int clientId;
  const ClientDetailScreen({super.key, required this.clientId});

  @override
  State<ClientDetailScreen> createState() => _ClientDetailScreenState();
}

class _ClientDetailScreenState extends State<ClientDetailScreen> {
  Client? _client;
  List<ClientNote> _notes = const [];
  List<UserDocument> _documents = const [];
  Map<String, dynamic>? _recall; // next pending recall, from the server
  double _balance = 0; // outstanding dues (positive = they owe)
  String? _error;
  bool _busy = false;
  bool _uploading = false;
  final _noteCtl = TextEditingController();
  int _seenVersion = DocumentEvents.version.value;

  @override
  void initState() {
    super.initState();
    // Reload when a document is filed here from elsewhere — e.g. the
    // assistant's "save this in Manish's section" while this file is open.
    DocumentEvents.version.addListener(_onDocumentsChanged);
    _load();
  }

  @override
  void dispose() {
    DocumentEvents.version.removeListener(_onDocumentsChanged);
    _noteCtl.dispose();
    super.dispose();
  }

  void _onDocumentsChanged() {
    if (DocumentEvents.version.value == _seenVersion) return;
    _seenVersion = DocumentEvents.version.value;
    _load();
  }

  Future<void> _load() async {
    try {
      final p = await ApiService.fetchClientProfile(widget.clientId);
      if (!mounted) return;
      setState(() {
        _client = p.client;
        _notes = p.notes;
        _documents = p.documents;
        _recall = p.recall;
        _balance = p.balance;
        _error = null;
      });
    } catch (_) {
      if (mounted) setState(() => _error = "Unable to load this case file.");
    }
  }

  Future<void> _addNote() async {
    final text = _noteCtl.text.trim();
    if (text.isEmpty || _busy) return;
    setState(() => _busy = true);
    try {
      final note = await ApiService.addClientNote(widget.clientId, text);
      if (!mounted) return; // user backed out while the request ran
      _noteCtl.clear();
      setState(() => _notes = [note, ..._notes]);
    } catch (_) {
      _toast("Unable to save the note. Check your connection.");
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _attachDocument() async {
    // The theme's sheet, and the app's grouped rows in it (2026-09-30).
    final source = await showAppSheet<String>(
      context: context,
      builder: (ctx) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
          child: GroupedCard(
            dividerInset: 60,
            children: [
              AppleRow(
                leading: IconTile(Icons.photo_camera_rounded, AppleColors.blue),
                title: 'Take a Photo',
                onTap: () => Navigator.pop(ctx, 'camera'),
              ),
              AppleRow(
                leading:
                    IconTile(Icons.photo_library_rounded, AppleColors.blue),
                title: 'Select from Gallery',
                onTap: () => Navigator.pop(ctx, 'gallery'),
              ),
              AppleRow(
                leading:
                    IconTile(Icons.picture_as_pdf_rounded, AppleColors.red),
                title: 'Select a PDF',
                onTap: () => Navigator.pop(ctx, 'pdf'),
              ),
            ],
          ),
        ),
      ),
    );
    if (source == null || !mounted) return;

    List<int>? bytes;
    String filename = 'document';
    String mime = 'image/jpeg';
    try {
      if (source == 'pdf') {
        final picked = await FilePicker.platform.pickFiles(
            type: FileType.custom,
            // Not PDFs only: a case file is as likely to be a Word draft,
            // a fee sheet or a deck, and the server reads all of them.
            allowedExtensions: const [
              'pdf', 'docx', 'xlsx', 'pptx', 'csv', 'txt', 'rtf'
            ],
            withData: true);
        final f = (picked != null && picked.files.isNotEmpty)
            ? picked.files.first
            : null;
        if (f?.bytes == null) return;
        bytes = f!.bytes!;
        filename = f.name;
        mime = mimeForFilename(f.name);
      } else {
        final shot = await ImagePicker().pickImage(
          source: source == 'camera' ? ImageSource.camera : ImageSource.gallery,
          maxWidth: 1920,
          maxHeight: 1920,
          imageQuality: 82,
        );
        if (shot == null) return;
        bytes = await shot.readAsBytes();
        filename = 'case_${DateTime.now().millisecondsSinceEpoch}.jpg';
      }
    } catch (_) {
      _toast("Unable to open the file. Check the app's permissions.");
      return;
    }

    setState(() {
      _busy = true;
      _uploading = true;
    });
    try {
      final result = await ApiService.uploadDocumentDetailed(
        bytes: bytes,
        filename: filename,
        mimeType: mime,
        note: 'Filed under ${_client?.name ?? "this case"}',
        clientId: widget.clientId,
      );
      _seenVersion = DocumentEvents.version.value; // our own bump
      // The server tells us where it filed it. Anything but THIS case file
      // is a failure from the user's point of view — say so.
      if (result.filedUnderClient && result.clientId == widget.clientId) {
        await _load(); // pull the fresh linked list (analysis lands later)
        _toast('Saved to ${_client?.name ?? "this"}\'s file.');
      } else {
        await _load();
        _toast("The document was saved to My Documents, not to this file.");
      }
    } on DocumentUploadException catch (e) {
      _toast(e.message.isNotEmpty
          ? "Unable to upload the document: ${e.message}"
          : "Unable to upload the document. Nothing was saved.");
    } catch (_) {
      _toast("Unable to upload the document. Check your connection and try again.");
    } finally {
      if (mounted) {
        setState(() {
          _busy = false;
          _uploading = false;
        });
      }
    }
  }

  /// Deletes a document from this case file — and from the account.
  Future<bool> _deleteDocument(UserDocument d) async {
    final ok = await confirmDeleteDocument(context, d,
        where: "${_client?.name ?? 'this'}'s file");
    if (!ok || !mounted) return false;
    try {
      await ApiService.deleteDocument(d.id);
      _seenVersion = DocumentEvents.version.value;
      if (!mounted) return true;
      setState(() => _documents =
          _documents.where((x) => x.id != d.id).toList(growable: false));
      return true;
    } catch (_) {
      _toast("Unable to delete. Check your connection and try again.");
      return false;
    }
  }

  void _openDocument(UserDocument d) =>
      openDocument(context, d, within: _documents, onDelete: _deleteDocument);

  Future<void> _shareDocument(UserDocument d) async {
    try {
      await shareDocumentFile(d);
    } catch (_) {
      _toast("Unable to prepare the document for sharing.");
    }
  }

  Future<void> _edit() async {
    if (_client == null) return;
    final updated = await showAppSheet<Client>(
      context: context,
      isScrollControlled: true,
      builder: (_) => _EditClientSheet(existing: _client),
    );
    if (updated != null && mounted) setState(() => _client = updated);
  }

  Future<void> _delete() async {
    final n = _documents.length;
    final docsLine = n == 0
        ? ''
        : n == 1
            ? ' and the 1 document filed in it'
            : ' and the $n documents filed in it';
    final ok = await showAppDialog<bool>(
      context: context,
      builder: (_) => AlertDialog(
        title: Text('Delete ${_client?.name ?? 'this case file'}',
            style: TextStyle(color: Neon.textHi)),
        content: Text(
          'This permanently removes the case file, its notes$docsLine. '
          'This cannot be undone.',
          style: TextStyle(color: Neon.textLo, height: 1.4),
        ),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(context, false),
              child: const Text('Cancel')),
          TextButton(
              onPressed: () => Navigator.pop(context, true),
              child: Text('Delete',
                  style: TextStyle(color: Neon.errorInk))),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    try {
      await ApiService.deleteClient(widget.clientId);
      if (mounted) Navigator.of(context).pop();
    } catch (_) {
      _toast("Unable to delete. Please try again.");
    }
  }

  void _toast(String msg) {
    if (!mounted) return;
    AppFeedback.show(msg, context: context);
  }

  String _day(int ms) {
    final d = DateTime.fromMillisecondsSinceEpoch(ms);
    return '${d.day}/${d.month}/${d.year}';
  }

  @override
  Widget build(BuildContext context) {
    final c = _client;
    // Under the night sky (2026-09-30); the bar's buttons are named.
    return NeonScaffold(
      appBar: appleAppBar(
        context,
        c?.name ?? 'Case File',
        actions: [
          IconButton(
              tooltip: 'Edit',
              icon: Icon(Icons.edit_rounded, color: Neon.textLo, size: 20),
              onPressed: c == null ? null : _edit),
          IconButton(
              tooltip: 'Delete',
              icon: Icon(Icons.delete_outline_rounded,
                  color: Neon.textLo, size: 20),
              onPressed: c == null ? null : _delete),
        ],
      ),
      body: SafeArea(
        child: c == null
            ? (_error != null
                ? NeonErrorState(
                    message: _error!,
                    onRetry: () {
                      setState(() => _error = null);
                      _load();
                    })
                : const NeonLoader.page())
            : RefreshIndicator(
                color: Neon.violet,
                onRefresh: _load,
                child: ListView(
                  physics: const AlwaysScrollableScrollPhysics(),
                  padding: const EdgeInsets.fromLTRB(16, 4, 16, 24),
                  children: [
                    // Doctors: the visit's actions, one tap each, on top.
                    if (Persona.proKind != null) ...[
                      _doctorActions(c),
                      const SizedBox(height: 18),
                    ],
                    const GroupLabel('Details'),
                    _detailsGroup(c),
                    const SizedBox(height: 24),
                    Row(
                      children: [
                        Expanded(
                          child: GroupLabel(_documents.isEmpty
                              ? 'Documents'
                              : 'Documents (${_documents.length})'),
                        ),
                        TextButton.icon(
                          onPressed: _busy ? null : _attachDocument,
                          icon: Icon(Icons.add_rounded,
                              size: 16, color: Neon.violet),
                          label: Text('Attach',
                              style: TextStyle(
                                  color: Neon.violet,
                                  fontSize: 13,
                                  fontWeight: FontWeight.w600)),
                        ),
                      ],
                    ),
                    if (_uploading)
                      Padding(
                        padding: const EdgeInsets.only(bottom: 10),
                        child: Row(
                          children: [
                            const NeonLoader.inline(
                                size: 14, semanticLabel: 'Uploading'),
                            const SizedBox(width: 10),
                            Text('Uploading…',
                                style: TextStyle(
                                    color: Neon.textLo,
                                    fontSize: NeonType.footnote)),
                          ],
                        ),
                      ),
                    if (_documents.isEmpty && !_uploading)
                      _emptyRow(
                        Icons.description_outlined,
                        'No documents attached',
                        'Attach reports, prescriptions or scans. '
                            'They remain in ${c.name}\'s file only.',
                        tone: NeonTone.info,
                        actionLabel: 'Attach',
                        onAction: _busy ? null : _attachDocument,
                      )
                    else
                      for (final d in _documents)
                        Padding(
                          padding: const EdgeInsets.only(bottom: 8),
                          child: DocumentListTile(
                            document: d,
                            onOpen: () => _openDocument(d),
                            onShare: () => _shareDocument(d),
                            onDelete: () => _deleteDocument(d),
                          ),
                        ),
                    const SizedBox(height: 24),
                    const GroupLabel('Case Notes'),
                    _noteComposer(),
                    if (_notes.isEmpty)
                      _emptyRow(
                        Icons.sticky_note_2_outlined,
                        'No notes yet',
                        tone: NeonTone.tip,
                        'Dated notes added here are read back '
                            'when you ask about ${c.name}.',
                      )
                    else
                      GroupedCard(
                        children: [for (final n in _notes) _noteRow(n)],
                      ),
                  ],
                ),
              ),
      ),
    );
  }

  /// A SECTION'S EMPTY STATE, COMPACT (2026-09-30): the page-level
  /// NeonEmptyState's lit tile and words on the raised card, sized for a
  /// section of a page rather than the whole of it — with the section's
  /// next step as a lit pill where there is one.
  Widget _emptyRow(IconData icon, String title, String body,
      {NeonTone tone = NeonTone.brand,
      String? actionLabel,
      VoidCallback? onAction}) {
    return RimCard(
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          ToneTile(icon, tone, size: 34),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(title,
                    style: NeonType.manrope(NeonType.body, FontWeight.w600)
                        .copyWith(color: Neon.textHi)),
                const SizedBox(height: 2),
                Text(body,
                    style: TextStyle(
                        color: Neon.textLo,
                        fontSize: NeonType.footnote,
                        height: 1.35)),
                if (actionLabel != null) ...[
                  const SizedBox(height: 6),
                  NeonPill(
                    label: actionLabel,
                    icon: Icons.add_rounded,
                    tone: tone,
                    onPressed: onAction,
                  ),
                ],
              ],
            ),
          ),
        ],
      ),
    );
  }

  /// The doctor's visit toolbar: everything that happens with a patient in
  /// the room, reachable without leaving the file. Each refreshes the file
  /// when it returns, so the new note / document / recall shows at once.
  Widget _doctorActions(Client c) {
    Future<void> go(Future<dynamic> Function() open) async {
      HapticFeedback.selectionClick();
      final changed = await open();
      if (changed == true && mounted) _load();
    }

    Widget act(IconData icon, String label, Future<dynamic> Function() open) {
      return Expanded(
        child: Material(
          color: Neon.violet.withValues(alpha: 0.10),
          borderRadius: BorderRadius.circular(12),
          child: InkWell(
            borderRadius: BorderRadius.circular(12),
            onTap: () => go(open),
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: 11),
              child: Column(children: [
                Icon(icon, color: Neon.violet, size: 21),
                const SizedBox(height: 4),
                Text(label,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                        color: Neon.violet,
                        fontSize: 12,
                        fontWeight: FontWeight.w600)),
              ]),
            ),
          ),
        ),
      );
    }

    Future<dynamic> push(Widget w) =>
        Navigator.of(context).push(MaterialPageRoute(builder: (_) => w));
    // Each profession's visit toolbar (2026-11-14).
    final acts = switch (Persona.value) {
      'advocate' => [
          act(Icons.gavel_rounded, 'New Case', () => newCaseSheet(context, client: c)),
          act(Icons.edit_note_rounded, 'Draft',
              () => push(LegalDraftScreen(clientId: c.id, clientName: c.name))),
          act(Icons.event_available_rounded, 'Book', () => bookAppointment(context, patient: c)),
          act(Icons.receipt_long_rounded, 'Bill Fee',
              () => push(InvoiceEditorScreen(clientId: c.id, clientName: c.name, presetLine: 'Professional fee'))),
          act(Icons.currency_rupee_rounded, 'Payment', () => recordPayment(context, patient: c)),
        ],
      'business' => [
          act(Icons.receipt_long_rounded, 'Invoice',
              () => push(InvoiceEditorScreen(clientId: c.id, clientName: c.name))),
          act(Icons.request_quote_rounded, 'Quote',
              () => push(InvoiceEditorScreen(kind: 'quote', clientId: c.id, clientName: c.name))),
          act(Icons.event_available_rounded, 'Meeting', () => bookAppointment(context, patient: c)),
          act(Icons.event_repeat_rounded, 'Follow-up', () => scheduleFollowUp(context, patient: c)),
          act(Icons.currency_rupee_rounded, 'Payment', () => recordPayment(context, patient: c)),
        ],
      _ => [
          act(Icons.record_voice_over_rounded, 'Consult', () => push(ConsultNoteScreen(patient: c))),
          act(Icons.medication_rounded, 'Rx', () => push(PrescriptionScreen(patient: c))),
          act(Icons.event_available_rounded, 'Book', () => bookAppointment(context, patient: c)),
          act(Icons.event_repeat_rounded, 'Follow-up', () => scheduleFollowUp(context, patient: c)),
          act(Icons.currency_rupee_rounded, 'Payment', () => recordPayment(context, patient: c)),
        ],
    };
    return Row(children: [
      for (var i = 0; i < acts.length; i++) ...[
        if (i > 0) const SizedBox(width: 6),
        acts[i],
      ],
    ]);
  }

  String _recallLine() {
    final r = _recall;
    if (r == null) return '';
    final due = (r['dueAt'] as num?)?.toInt() ?? 0;
    if (due <= 0) return '';
    final d = DateTime.fromMillisecondsSinceEpoch(due);
    const months = [
      'Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun',
      'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'
    ];
    final note = (r['note'] ?? '').toString();
    return 'Next recall: ${d.day} ${months[d.month - 1]} ${d.year}'
        '${note.isNotEmpty ? ' — $note' : ''}';
  }

  String _balanceLine() {
    if (_balance > 0) return 'Outstanding ${rupees(_balance)}';
    if (_balance < 0) return 'In credit ${rupees(-_balance)}';
    return '';
  }

  Widget _detailsGroup(Client c) {
    final recallLine = _recallLine();
    final balanceLine = _balanceLine();
    final rows = <Widget>[
      AppleRow(
        title: _kindLabel(c.kind),
        subtitle: 'Since ${_day(c.createdAt)}',
      ),
      if (recallLine.isNotEmpty)
        AppleRow(
          leading:
              IconTile(Icons.event_repeat_rounded, AppleColors.orange),
          title: recallLine,
        ),
      if (balanceLine.isNotEmpty)
        AppleRow(
          leading:
              IconTile(Icons.currency_rupee_rounded, AppleColors.green),
          title: balanceLine,
        ),
      if (c.summary.isNotEmpty)
        AppleRow(
          leading: IconTile(Icons.info_outline_rounded, AppleColors.gray),
          title: c.summary,
          titleMaxLines: 6,
        ),
      if (c.phone.isNotEmpty)
        AppleRow(
          leading: IconTile(Icons.call_rounded, AppleColors.gray),
          title: c.phone,
        ),
      if (c.email.isNotEmpty)
        AppleRow(
          leading: IconTile(Icons.mail_outline_rounded, AppleColors.gray),
          title: c.email,
        ),
      if (c.tags.isNotEmpty)
        AppleRow(
          leading: IconTile(Icons.sell_outlined, AppleColors.gray),
          title: c.tags,
          titleMaxLines: 3,
        ),
    ];
    if (rows.length == 1) {
      rows.add(AppleRow(
        title: 'No details yet. Tap the pencil to add them.',
        titleColor: Neon.textDim,
        titleMaxLines: 2,
      ));
    }
    return GroupedCard(dividerInset: 60, children: rows);
  }

  Widget _noteComposer() {
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Row(
        children: [
          Expanded(
            child: TextField(
              controller: _noteCtl,
              style: TextStyle(color: Neon.textHi, fontSize: 14),
              minLines: 1,
              maxLines: 3,
              decoration: InputDecoration(
                hintText: 'Add a dated note…',
                hintStyle: TextStyle(color: Neon.textDim),
                filled: true,
                fillColor: Neon.surfaceHigh,
                contentPadding:
                    const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
                border: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(12),
                  borderSide: BorderSide.none,
                ),
              ),
            ),
          ),
          const SizedBox(width: 8),
          IconButton(
            tooltip: 'Add Note',
            onPressed: _busy ? null : _addNote,
            icon: Icon(Icons.send_rounded, color: Neon.violet),
          ),
        ],
      ),
    );
  }

  Widget _noteRow(ClientNote n) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 2, 4, 10),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Text(_day(n.createdAt),
                  style: TextStyle(
                      color: Neon.textDim, fontSize: NeonType.caption)),
              const Spacer(),
              // 48 dp to the finger and named (2026-09-30): it was a bare
              // 15 dp cross.
              IconButton(
                tooltip: 'Delete Note',
                visualDensity: VisualDensity.compact,
                onPressed: () async {
                  try {
                    await ApiService.deleteClientNote(widget.clientId, n.id);
                    if (!mounted) return;
                    setState(() =>
                        _notes = _notes.where((x) => x.id != n.id).toList());
                  } catch (_) {
                    _toast("Unable to delete the note.");
                  }
                },
                icon:
                    Icon(Icons.close_rounded, size: 16, color: Neon.textDim),
              ),
            ],
          ),
          const SizedBox(height: 4),
          Text(n.text,
              style: TextStyle(
                  color: Neon.textHi, fontSize: 14, height: 1.35)),
        ],
      ),
    );
  }
}

/* ====================================================================== */
/* Add / edit sheet                                                        */
/* ====================================================================== */

class _EditClientSheet extends StatefulWidget {
  final Client? existing;
  const _EditClientSheet({this.existing});

  @override
  State<_EditClientSheet> createState() => _EditClientSheetState();
}

class _EditClientSheetState extends State<_EditClientSheet> {
  late final _name = TextEditingController(text: widget.existing?.name ?? '');
  late final _summary =
      TextEditingController(text: widget.existing?.summary ?? '');
  late final _phone = TextEditingController(text: widget.existing?.phone ?? '');
  late final _email = TextEditingController(text: widget.existing?.email ?? '');
  late String _kind =
      widget.existing?.kind ?? (Persona.isDoctor ? 'patient' : 'client');
  bool _saving = false;
  String? _error;

  @override
  void dispose() {
    _name.dispose();
    _summary.dispose();
    _phone.dispose();
    _email.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    final name = _name.text.trim();
    if (name.isEmpty) {
      setState(() => _error = 'Enter a name.');
      return;
    }
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      final Client result;
      if (widget.existing == null) {
        result = await ApiService.createClient(
          name: name,
          kind: _kind,
          summary: _summary.text.trim(),
          phone: _phone.text.trim(),
          email: _email.text.trim(),
        );
      } else {
        result = await ApiService.updateClient(widget.existing!.id, {
          'name': name,
          'kind': _kind,
          'summary': _summary.text.trim(),
          'phone': _phone.text.trim(),
          'email': _email.text.trim(),
        });
      }
      if (mounted) Navigator.of(context).pop(result);
    } catch (_) {
      if (mounted) {
        setState(() {
          _saving = false;
          _error = "Unable to save. Check your connection.";
        });
      }
    }
  }

  InputDecoration _dec(String label) => InputDecoration(
        labelText: label,
        labelStyle: TextStyle(color: Neon.textDim),
        filled: true,
        fillColor: Neon.surfaceHigh,
        border: OutlineInputBorder(
          borderRadius: BorderRadius.circular(12),
          borderSide: BorderSide.none,
        ),
      );

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: EdgeInsets.only(
        left: 20,
        right: 20,
        top: 20,
        bottom: MediaQuery.of(context).viewInsets.bottom + 20,
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            widget.existing == null ? 'New Case File' : 'Edit Case File',
            style: NeonType.cardTitle.copyWith(color: Neon.textHi),
          ),
          const SizedBox(height: 14),
          TextField(
              controller: _name,
              style: TextStyle(color: Neon.textHi),
              decoration: _dec('Full Name *')),
          const SizedBox(height: 10),
          Wrap(
            spacing: 8,
            children: [
              for (final k in const [
                'patient',
                'client',
                'student',
                'customer',
              ])
                // The theme's chip (2026-09-30).
                ChoiceChip(
                  label: Text(_kindLabel(k)),
                  selected: _kind == k,
                  onSelected: (_) => setState(() => _kind = k),
                ),
            ],
          ),
          const SizedBox(height: 10),
          TextField(
              controller: _summary,
              style: TextStyle(color: Neon.textHi),
              decoration:
                  _dec('One-line summary (e.g. "42M, type-2 diabetic")')),
          const SizedBox(height: 10),
          TextField(
              controller: _phone,
              keyboardType: TextInputType.phone,
              style: TextStyle(color: Neon.textHi),
              decoration: _dec('Phone Number')),
          const SizedBox(height: 10),
          TextField(
              controller: _email,
              keyboardType: TextInputType.emailAddress,
              style: TextStyle(color: Neon.textHi),
              decoration: _dec('Email')),
          if (_error != null) ...[
            const SizedBox(height: 10),
            Text(_error!,
                style: TextStyle(
                    color: Neon.errorInk, fontSize: NeonType.footnote)),
          ],
          const SizedBox(height: 16),
          ApplePrimaryButton(
            label: _saving ? 'Saving…' : 'Save',
            onPressed: _saving ? null : _save,
          ),
        ],
      ),
    );
  }
}
