# Privacy

JARVIS is designed to be safe for confidential documents.

* **No network code.** The app and JarvisCore contain no networking APIs, no analytics, no crash reporters,
  no third-party SDKs and no cloud language model. CI (`scripts/ci/privacy-guards.sh`) fails if `URLSession`,
  `NWConnection`, web views or URLs appear in the app sources, or if a remote Swift package is referenced.
* **On-device understanding only.** Foundation Models, Vision text recognition, PDFKit and NaturalLanguage all run
  on the iPhone. Speech recognition is forced on-device (`requiresOnDeviceRecognition`); if the device cannot do that for
  the user's language, JARVIS does not listen and offers typing instead rather than falling back to server recognition.
* **Access is explicit.** JARVIS sees only folders the user adds in the Folders tab (iOS security-scoped bookmarks),
  and never the Photos library, contacts, or other apps' data. Removing a folder never touches its contents.
* **Data JARVIS stores** (Application Support, file protection "until first user authentication", excluded from backup
  for the bookmark list): the folder list with bookmarks, and the operation journal (relative file paths of moves, command text).
  The journal is plain JSON Lines so it can be inspected.
* **Privacy manifest** (`App/Resources/PrivacyInfo.xcprivacy`): no tracking, no collected data; required-reason APIs
  declared: file timestamps (3B52.1, user-granted files) and UserDefaults (CA92.1, own settings).
* **Spoken output** never contains file names (they could be overheard); only folder names the user chose and counts.
  File names appear on screen in the preview and History.
* **Prompt injection.** File names, text, OCR output and model output are untrusted. They can influence a sanitized
  folder label, title or date, and nothing else: they cannot choose paths outside the authorized root, run commands or
  trigger another action (see `ProposalValidator`).
* **Logging** uses `os.Logger` with private interpolation for anything derived from files.
