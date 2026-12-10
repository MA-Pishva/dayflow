# Dayflow

Dayflow is an organizer panel for [Noctalia Shell](https://github.com/noctalia-dev/noctalia-shell). It brings Google Calendar, Google Tasks, and Google Keep notes into a single desktop panel, with a local Python helper handling OAuth and API requests.

The project is intended for local use and self-hosted development. It is not submitted to the Noctalia plugin store. The existing Noctalia plugin ID and source folder are retained for compatibility with existing installations; the visible app name is **Dayflow**.

## Features

- **Calendar:** Month, week, day, and upcoming views; multi-calendar selection; search; event colors; recurring events; birthday events; all-day and timed events.
- **Invitations and meetings:** Add required or optional guests, view RSVP status, check free/busy availability, and create or join Google Meet conferences.
- **Drive attachments:** Search Drive files and attach them to calendar events.
- **Tasks:** Create, edit, complete, star, move, and delete tasks; manage task lists; clear completed tasks; and create one-level subtasks. The Today view includes overdue and undated active tasks so synced Google Tasks remain visible.
- **Keep Notes:** Sync, search, create, and delete Google Keep notes. The public Keep API does not provide a note-content update operation; Keep API access is limited to supported Google Workspace accounts with administrator access enabled.
- **Subtask ownership:** Subtasks identify their parent task, including when a filter hides the parent card.
- **Multi-account UI:** Add and switch between authorized Google accounts.
- **Fast, recoverable editing:** Changes appear immediately while saving. If the service returns an error or times out, the UI restores the previous data and displays an error.
- **Persian text:** Labels containing Persian/Arabic-script text use Vazirmatn. Noctalia's input controls use the host's default input font.
- **Local-first OAuth:** The plugin opens the system browser and uses OAuth 2.0 with PKCE and a loopback callback. Tokens are stored in Linux Secret Service; there is no Dayflow-hosted backend.

## Requirements

- Noctalia Shell **5.6.0 or newer** (Plugin API 56 or compatible).
- Linux with Python 3.
- A Secret Service provider, such as GNOME Keyring or KWallet, plus `secret-tool`.
- `xdg-utils` for opening links in the desktop browser.
- Vazirmatn installed on the system to use that font for Persian/Arabic-script labels.

On Arch Linux or CachyOS:

```sh
sudo pacman -S --needed python libsecret xdg-utils
```

Make sure your keyring is installed, running, and unlocked in your desktop session.

## Install locally in Noctalia

Clone this repository, then register the local plugin directory:

```sh
git clone https://github.com/<your-account>/<your-repository>.git
noctalia msg plugins source add local path /absolute/path/to/<your-repository>
noctalia msg plugins enable pishvatir_404/google-organizer
```

Replace the example GitHub URL and absolute path with your repository and its location. The `google-organizer` portion of the plugin ID is an internal compatibility identifier; Noctalia displays the plugin as **Dayflow**.

Alternatively, open **Noctalia Settings → Plugins → Add source → Local**, select the cloned repository, and enable **Dayflow**.

### Bar placement

Open **Noctalia Settings → Bar → Widgets**, add **Dayflow** to the left side of the bar, and place it beside the clock. The panel is configured to attach at the top-left.

To open the panel from the clock, set the clock's left-click action to:

```text
panel-toggle pishvatir_404/google-organizer:organizer
```

The internal panel ID is retained for compatibility.

## Configure a Google OAuth client for personal use

Dayflow accesses Google data on your behalf. You create a Google Cloud project and OAuth Desktop client once for your own use; the plugin does not include a shared developer client. **Do not put your client secret, access token, or refresh token in this repository.**

### 1. Create or select your Google Cloud project

1. Open the [Google Cloud Console](https://console.cloud.google.com/).
2. Create a project for Dayflow, or select a project you already own and use for this plugin.
3. Keep the project under your control. Do not use a client ID copied from an unrelated app.

### 2. Enable the APIs

In **APIs & Services → Library**, enable:

- **Google Calendar API**
- **Google Tasks API**
- **Google Drive API** for Drive search and event attachments
- **Google Keep API** for notes (supported Workspace accounts only)

Dayflow requests the Drive read-only OAuth scope and Google Keep scope. Drive attachments are optional in the UI. Google Keep API access requires a supported Workspace account and may need to be enabled by an administrator. If you do not want to grant either scope, stop here and have it removed from the code before authorizing.

### 3. Configure Google Auth Platform for your usage

Open **Google Auth Platform** in the Cloud Console. In the audience step shown by the current setup flow, choose **External**. Choose **Internal** only if you use a managed Google Workspace organization and the app should be restricted to that organization; it is not for a personal Gmail account.

Leave the app in **Testing** for personal use and add each Google account you intend to sign in with under **Test users**. Do not publish the app for this personal-use setup.

In **Branding**, enter a recognizable app name such as **Dayflow**, a support email, and a developer contact email. For a personal testing app, do not submit production verification unless Google requires it for your intended use.

### 4. Declare the scopes Dayflow requests

In **Data Access**, add the scopes used by the current code:

```text
openid
email
profile
https://www.googleapis.com/auth/calendar
https://www.googleapis.com/auth/tasks
https://www.googleapis.com/auth/drive.readonly
```

These grant identity information, calendar access, task access, and read-only Drive access. Google classifies scopes in the Console. Review each classification and only proceed if you are comfortable granting the listed permissions. The Calendar and Drive scopes provide broad access to the respective data; use the [Google OAuth scopes reference](https://developers.google.com/identity/protocols/oauth2/scopes) for descriptions.

With an External app in Testing, Google may show an unverified-app warning and limits authorization to the test users you listed. Google also documents that refresh tokens for testing projects can expire after seven days when requesting scopes beyond basic profile information; you may need to authorize again. This is expected for a personal testing configuration.

### 5. Create a Desktop OAuth client

1. Open **Google Auth Platform → Clients**.
2. Select **Create client** and choose **Desktop app** (not Web application).
3. Give it a label such as `Dayflow desktop`.
4. Create it and copy the **Client ID**.

Dayflow uses a local loopback callback and PKCE. For this Desktop client, do not invent a website redirect URL or switch the client to a Web application. A client secret is not needed for this public desktop-app flow; never commit or share one.

### 6. Enter the Client ID and sign in

1. Open **Dayflow → Google Accounts** in Noctalia.
2. Open the OAuth settings if the Client ID fields are collapsed.
3. Paste the Desktop **Client ID** and save it.
4. Click **Sign in with Google**, select the account you added as a test user, review the consent screen, and grant the requested permissions.
5. Complete the flow in your browser. The browser returns to Dayflow through the local callback.

The Client ID is an identifier, not a password. Still, keep your personal project configuration out of public documentation and never publish OAuth tokens or keyring data.

## Data and security notes

- OAuth is performed in the system browser using PKCE and a local loopback callback.
- The Python helper talks directly to Google APIs; Dayflow does not run a remote sync server.
- OAuth tokens and OAuth client configuration are stored through Linux Secret Service. Cached organizer data and temporary files are kept in Noctalia's plugin data directory.
- Google account data is sensitive. Keep your operating system account and keyring protected, and review Google's API and OAuth policies before changing the requested scopes.
- Do not commit credentials, token files, `.env` files, or personal account data.

## Development and validation

Python helper tests use the standard library and local test fixtures; they do not require your Google account or live API credentials.

```sh
./scripts/validate.sh
```

The script validates manifests and translations, runs the Python unit tests, scans for accidental credentials, and runs `noctalia plugins lint` when Noctalia is available.

## Troubleshooting

- **`invalid_client`:** Confirm that the Client ID belongs to the selected Cloud project and that the client type is **Desktop app**.
- **Access blocked / test user error:** Add the exact Google account to **Google Auth Platform → Audience → Test users**. Make sure the project is still in Testing.
- **Unverified-app warning:** This can appear for a personal External Testing app. Only continue if the OAuth client is yours and you recognize the requested scopes.
- **Sign-in expires after several days:** Testing-mode refresh tokens can expire after seven days for scopes beyond basic profile access. Sign in again.
- **Secret Service error:** Unlock GNOME Keyring/KWallet and confirm `secret-tool` is installed.
- **Drive search or attachments fail:** Enable Google Drive API and confirm you granted the Drive read-only scope.
- **Keep Notes are unavailable:** Enable Google Keep API, re-verify the Google account to grant the Keep scope, and confirm the account and administrator permit Keep API access. Notes already cached by Dayflow remain available if a later Keep sync is denied.
- **Browser does not return to the panel:** Keep the Desktop app client type; allow the local callback; and avoid launching Firefox with `--no-remote` or `-no-remote` if you expect links to reach an existing Firefox session.

## License

MIT. See [LICENSE](./LICENSE).
