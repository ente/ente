use std::{io::IsTerminal, num::NonZeroUsize, path::PathBuf};

use clap::{
    Arg, ArgAction, ArgGroup, Args, CommandFactory, Parser, Subcommand, ValueEnum,
    builder::{PossibleValuesParser, TypedValueParser},
};
use clap_complete::Shell;
use ente_location::Coordinate;
use ente_photos::{
    calendar::CalendarDate,
    discover::{CATEGORIES, Category},
    similar_images::{DEFAULT_DISTANCE, DISTANCE_RANGE},
};
use serde::{Deserialize, Serialize};

#[derive(Parser)]
#[command(
    name = "ente",
    version,
    about = "Ente client for terminals and agents",
    after_help = "Documentation: https://ente.com/help/cli/"
)]
pub struct Cli {
    #[command(flatten, next_help_heading = "Global options")]
    pub options: Options,
    #[command(subcommand)]
    pub command: Command,
}

pub fn command() -> clap::Command {
    let command = Cli::command().disable_help_subcommand(true);
    let help = help_command(&command)
        .name("help")
        .about("Print help for a command or topic")
        .disable_help_flag(false)
        .arg(
            Arg::new("all")
                .long("all")
                .action(ArgAction::SetTrue)
                .help("Print help for all commands"),
        )
        .subcommand(clap::Command::new("migration").about("Show changes from earlier CLI versions"))
        .subcommand(clap::Command::new("help").about("Show help options and topics"));
    command
        // Restore nested help after Clap propagates the root's setting.
        .mut_subcommands(|child| child.defer(|child| child.disable_help_subcommand(false)))
        .subcommand(help)
}

fn help_command(command: &clap::Command) -> clap::Command {
    clap::Command::new(command.get_name().to_owned())
        .about(command.get_about().cloned().unwrap_or_default())
        .hide(command.is_hide_set())
        .display_order(command.get_display_order())
        .disable_help_subcommand(true)
        .disable_help_flag(true)
        .subcommands(command.get_subcommands().map(help_command))
}

#[derive(Args)]
pub struct Options {
    #[arg(long, global = true, help = "Print the result as JSON")]
    pub json: bool,
    #[arg(long, global = true, help = "Use local data without network access")]
    pub offline: bool,
    #[arg(long, global = true, help = "Disable interactive prompts")]
    pub no_input: bool,
}

impl Options {
    pub fn can_prompt(&self) -> bool {
        !self.no_input
            && std::io::stderr().is_terminal()
            && (cfg!(unix) || std::io::stdin().is_terminal())
    }
}

pub const DEFAULT_LIST_LIMIT: u32 = 100;

#[derive(Args)]
pub struct ListArgs {
    #[arg(
        long,
        default_value_t = DEFAULT_LIST_LIMIT,
        value_parser = clap::value_parser!(u32).range(1..),
        help = "Maximum number of results shown"
    )]
    pub limit: u32,
    #[arg(long, conflicts_with = "limit", help = "List every result")]
    pub all: bool,
}

impl ListArgs {
    pub fn limit(&self) -> Option<u32> {
        (!self.all).then_some(self.limit)
    }
}

#[derive(Args)]
pub struct AccountSelector {
    #[arg(
        long,
        global = true,
        value_name = "NAME",
        help = "Use this account instead of the selected one"
    )]
    pub account: Option<String>,
}

#[derive(Subcommand)]
pub enum Command {
    #[command(about = "Manage Ente Photos")]
    Photos {
        #[command(flatten)]
        selector: AccountSelector,
        #[command(subcommand)]
        command: PhotosCommand,
    },
    #[command(about = "Manage Ente Locker")]
    Locker {
        #[command(flatten)]
        selector: AccountSelector,
        #[command(subcommand)]
        command: LockerCommand,
    },
    #[command(about = "Manage Ente Auth")]
    Auth {
        #[command(flatten)]
        selector: AccountSelector,
        #[command(subcommand)]
        command: AuthCommand,
    },
    #[command(about = "Share text through one-time encrypted links")]
    Paste {
        #[command(subcommand)]
        command: PasteCommand,
    },
    #[command(
        about = "Send feedback about the CLI to Ente",
        after_long_help = "Send MESSAGE, read it from --input PATH, or pipe feedback on stdin.
--input - explicitly reads stdin. Messages must be nonblank and at most
2,000 characters.

Sends your message, CLI version and OS to Ente's private feedback inbox.
Requires network access; no login needed.
Prints a receipt ID. With --json: {\"id\": \"...\"}.

Examples:
  ente feedback \"Export restarted after reconnecting\"
  ente feedback --input feedback.txt --json"
    )]
    Feedback(FeedbackArgs),
    #[command(about = "Manage Ente accounts")]
    Account {
        #[command(subcommand)]
        command: AccountCommand,
    },
    #[command(
        about = "Generate a vault key for unattended use",
        after_help = "Environment:
  ENTE_CLI_HOME       Directory for saved accounts and encrypted databases.
  ENTE_CLI_VAULT_KEY  Base64 key from `vault key generate`; bypasses the OS keychain.

Default locations:
  macOS:   ~/Library/Application Support/ente-cli
  Linux:   $XDG_DATA_HOME/ente-cli (defaults to ~/.local/share/ente-cli)
  Windows: %LOCALAPPDATA%\\ente-cli

Keep the same home and key across unattended invocations."
    )]
    Vault {
        #[command(subcommand)]
        command: VaultCommand,
    },
    #[command(
        about = "Print a shell completion script",
        after_help = "Enable completion in the current shell, or add the commands to its startup file:
  Bash (~/.bashrc):
    eval \"$(ente completion bash)\"
  Zsh (~/.zshrc):
    autoload -Uz compinit; compinit
    source <(ente completion zsh)
  PowerShell ($PROFILE):
    ente completion powershell | Out-String | Invoke-Expression
  Elvish (~/.config/elvish/rc.elv):
    eval (ente completion elvish | slurp)

Fish loads a saved script on demand. Write it once, and again after upgrading:
  mkdir -p ~/.config/fish/completions
  ente completion fish > ~/.config/fish/completions/ente.fish

Prints the script to stdout, including when --json is set."
    )]
    Completion {
        #[arg(help = "Shell to generate the script for")]
        shell: Shell,
    },
    #[command(about = "Administer an Ente server", after_long_help = ADMIN_HELP)]
    Admin {
        #[command(flatten)]
        selector: AccountSelector,
        #[arg(
            long,
            global = true,
            value_enum,
            help = "Saved app login; defaults to the only app, otherwise Photos"
        )]
        app: Option<App>,
        #[command(subcommand)]
        command: AdminCommand,
    },
}

#[derive(Subcommand)]
pub enum PasteCommand {
    #[command(
        about = "Create a one-time encrypted paste",
        after_long_help = "Supply TEXT or --input PATH; --input - reads stdin verbatim.
With neither, reads piped stdin.
Text cannot be blank. Limit: 4,000 characters; some emoji count as more than one.
Pastes expire after 24 hours.
With --password, uses ENTE_CLI_PASSWORD when set; otherwise prompts for a paste password and confirmation.
With --password --no-input, ENTE_CLI_PASSWORD is required.
Prints the paste URL. With --json: {\"url\": \"...\"}. Requires network access.

Example:
  ente paste create --input notes.txt"
    )]
    Create {
        #[arg(
            conflicts_with = "input",
            help = "Literal paste text; defaults to piped stdin"
        )]
        text: Option<String>,
        #[arg(
            long,
            value_name = "PATH|-",
            help = "Read plain UTF-8 text from a file, or stdin with -"
        )]
        input: Option<PathBuf>,
        #[arg(long, help = "Require a password to decrypt the paste")]
        password: bool,
        #[arg(long, help = "Ente API server; defaults to api.ente.com")]
        host: Option<String>,
        #[arg(
            long,
            default_value = "https://paste.ente.com",
            value_name = "URL",
            help = "Website used in the returned link"
        )]
        paste_origin: url::Url,
    },
    #[command(
        about = "Read a paste and delete it from the server",
        after_long_help = "Supply a URL including its #key fragment, or TOKEN --key KEY.
Protected pastes use ENTE_CLI_PASSWORD when set; otherwise prompt for the paste password.
Deletes the server copy before decryption, even if the password or key is wrong.
A wrong ENTE_CLI_PASSWORD fails immediately; prompted retries work only while this command stays running.
Prints the text without adding a newline. Terminal controls are escaped except tabs and newlines.
With --json: {\"text\": \"...\"}. --raw affects plain terminal output only. Requires network access."
    )]
    Consume {
        #[arg(value_name = "URL|TOKEN", help = "Paste URL or access token")]
        link_or_token: String,
        #[arg(long, help = "Decryption key when passing an access token")]
        key: Option<String>,
        #[arg(long, help = "Print text verbatim even on a terminal")]
        raw: bool,
        #[arg(long, help = "Ente API server; defaults to api.ente.com")]
        host: Option<String>,
    },
}

#[derive(Args)]
pub struct FeedbackArgs {
    #[arg(
        conflicts_with = "input",
        help = "Feedback text; defaults to piped stdin"
    )]
    pub message: Option<String>,
    #[arg(
        long,
        value_name = "PATH|-",
        help = "Read plain UTF-8 text from a file, or stdin with -"
    )]
    pub input: Option<PathBuf>,
    #[arg(
        long,
        hide = true,
        default_value = "https://feedback.ente.com",
        help = "Feedback server"
    )]
    pub feedback_origin: String,
}

#[derive(Subcommand)]
pub enum AuthCommand {
    #[command(about = "Make an authenticated API request", after_help = API_HELP)]
    Api(ApiArgs),
    #[command(about = "Find saved Auth codes and show their current values")]
    Code {
        #[command(subcommand)]
        command: CodeCommand,
    },
    #[command(about = "Export your Auth codes; encrypted by default")]
    #[command(
        after_long_help = "Refreshes Auth data first; --offline uses previously synced data.
Encrypted export uses ENTE_CLI_PASSWORD when set; otherwise prompts for an export password.
With --no-input, encrypted export requires ENTE_CLI_PASSWORD.
DIR receives dated backups. --output writes a new file, or backup bytes to stdout with -.
JSON summary fields: output, codes, failures.total. --json does not change backup contents.
Backups written to stdout have no summary.

Examples:
  ente auth export ~/Backups/Auth
  ente auth export --plaintext --output codes.txt"
    )]
    Export(AuthExportArgs),
    #[command(about = "Decrypt an Auth export without an account")]
    #[command(after_long_help = "Reads a backup without network access.
Uses ENTE_CLI_PASSWORD as the export password when set; otherwise prompts.
With --no-input, ENTE_CLI_PASSWORD is required.
Writes the decrypted backup to stdout, or a new --output file. --json only formats the file summary.")]
    Decrypt {
        #[arg(value_name = "PATH", help = "Encrypted Auth backup to decrypt")]
        input: PathBuf,
        #[arg(
            long,
            value_name = "PATH|-",
            help = "Write to a new file; defaults to stdout"
        )]
        output: Option<PathBuf>,
    },
}

#[derive(Subcommand)]
pub enum CodeCommand {
    #[command(about = "List saved codes without their secrets or current values")]
    #[command(
        after_long_help = "Refreshes Auth data first; --offline uses previously synced data.
Search matches an ID, a displayed name, or words across issuer and account name, ignoring case.
--website matches a saved AutoFill website or its subdomains.
Codes in Trash are not listed.
JSON includes id, name, issuer, accountName, type (totp, hotp or steam) and websites when set."
    )]
    List {
        #[arg(
            long,
            value_name = "TEXT",
            help = "Find codes by ID, displayed name or search words",
            value_parser = nonempty_query
        )]
        search: Option<String>,
        #[arg(
            long,
            value_name = "HOST",
            help = "Filter by AutoFill website (host or URL)",
            value_parser = website_host
        )]
        website: Option<String>,
        #[command(flatten)]
        list: ListArgs,
    },
    #[command(about = "Show one current TOTP or Steam code and its expiry")]
    #[command(
        after_long_help = "Refreshes Auth data first; --offline uses previously synced data.
An ID selects exactly. Otherwise match a name shown by list, or search words across issuer and account name.
Matching ignores case, and every search word must occur in either field.
Several matches fail and list candidates; narrow the search or use an ID.
Quote queries containing spaces.
A code in Trash must be restored in Ente Auth first.
JSON includes id, name, issuer, accountName, type, otp, validUntil (UTC) and websites when set.
HOTP values are not supported yet.
TOTP accounts can use a single-character Base32 secret.
Codes use your computer's clock. Make sure its date and time are correct.

Examples:
  ente auth code view github
  ente auth code view \"GitHub (alice@example.com)\""
    )]
    View {
        #[arg(
            help = "Code ID, displayed name or search words",
            value_parser = nonempty_query
        )]
        code: String,
    },
}

fn website_host(input: &str) -> Result<String, &'static str> {
    ente_auth::autofill::website_host(input).ok_or("enter a website such as example.com")
}

fn nonempty_query(query: &str) -> Result<String, String> {
    if query.trim().is_empty() {
        Err("supply a code ID or search text".into())
    } else {
        Ok(query.to_owned())
    }
}

#[derive(Args)]
pub struct AuthExportArgs {
    #[arg(
        value_name = "DIR",
        required_unless_present = "output",
        conflicts_with = "output",
        help = "Directory for dated backups"
    )]
    pub directory: Option<PathBuf>,
    #[arg(
        long,
        value_name = "PATH|-",
        help = "Write to a new file, or stdout with -"
    )]
    pub output: Option<PathBuf>,
    #[arg(long, help = "Export unencrypted otpauth:// links, one per line")]
    pub plaintext: bool,
}

#[derive(Subcommand)]
pub enum PhotosCommand {
    #[command(about = "Make an authenticated API request", after_help = API_HELP)]
    Api(ApiArgs),
    #[command(about = "Maintain an independent copy of your Photos library")]
    #[command(
        after_long_help = "Refreshes metadata and downloads originals to DESTINATION; requires network access.
Progress goes to stderr; the result goes to stdout. Use --json for a structured result.
JSON fields: output, complete, files, copies, changes, failures.
files counts distinct photos and videos; copies counts album copies (expected, completed, pending).
files and copies are null when the full export size could not be determined.
changes contains exported, metadataUpdated, renamed and movedToTrash counts; failures contains total and conflicts.

Examples:
  ente photos export ~/Pictures/Ente
  ente photos export ~/Pictures/Ente --album Holidays --account personal"
    )]
    Export(PhotosExportArgs),
    #[command(about = "Show storage usage, plan status and file count")]
    #[command(after_long_help = "Requires a Photos login and network access.
On a family plan, Used is yours and Family used is the shared total.

With --json, storage values are in bytes.
usedStorage, storageLimit and remainingStorage cover the whole plan.
storageLimit is planStorage plus bonusStorage.
userStorage and userFileCount are yours in Photos. userFileCount is null if unknown.
userStorageLimit is the cap set by your family admin, or null if there is none.
userAvailableStorage is how much you can still use within both limits.

The result also includes email, planExpiresAt (UTC), planActive and family.
An expired personal plan still counts in storageLimit when planActive is false.
family is null outside a family. Each entry in family.members has id, email,
status (admin, member or invited), admin, usedStorage and storageLimit (null without a cap).
The family total and each member's usedStorage include Locker storage.")]
    Usage,
    #[command(about = "Find and remove exact duplicate files")]
    Duplicates {
        #[command(subcommand)]
        command: DuplicatesCommand,
    },
    #[command(about = "Manage albums")]
    Album {
        #[command(subcommand)]
        command: AlbumCommand,
    },
    #[command(about = "Manage files")]
    File {
        #[arg(
            long,
            global = true,
            value_name = "ALBUM",
            help = "Limit to an album ID or exact name"
        )]
        album: Option<String>,
        #[command(subcommand)]
        command: FileCommand,
    },
    #[command(about = "See the people in your photos")]
    People {
        #[arg(
            long,
            global = true,
            value_name = "ALBUM",
            help = "Limit to an album ID or exact name"
        )]
        album: Option<String>,
        #[command(subcommand)]
        command: PeopleCommand,
    },
    #[command(about = "See where your files were taken")]
    Place {
        #[arg(
            long,
            global = true,
            value_name = "ALBUM",
            help = "Limit to an album ID or exact name"
        )]
        album: Option<String>,
        #[command(subcommand)]
        command: PlaceCommand,
    },
    #[command(about = "Browse your files by what they show")]
    Discover {
        #[arg(
            long,
            global = true,
            value_name = "ALBUM",
            help = "Limit to an album ID or exact name"
        )]
        album: Option<String>,
        #[command(subcommand)]
        command: DiscoverCommand,
    },
    #[command(about = "Find photos that look alike")]
    Similar {
        #[arg(
            long,
            global = true,
            value_name = "ALBUM",
            help = "Limit to an album ID or exact name"
        )]
        album: Option<String>,
        #[command(subcommand)]
        command: SimilarCommand,
    },
    #[command(about = "Export the machine learning data of your photos")]
    Ml {
        #[arg(
            long,
            global = true,
            value_name = "ALBUM",
            help = "Limit to an album ID or exact name"
        )]
        album: Option<String>,
        #[command(subcommand)]
        command: MlCommand,
    },
    #[command(about = "See today's memories, as the Ente Photos app picks them")]
    Memories {
        #[command(subcommand)]
        command: MemoriesCommand,
    },
    #[command(about = "Summarize a year of your photos, as Ente Rewind does")]
    #[command(after_long_help = REWIND_HELP)]
    Rewind(RewindArgs),
}

#[derive(Args)]
pub struct PhotosExportArgs {
    #[arg(
        long,
        value_name = "ALBUM",
        help = "Include an album ID or exact name; repeat for multiple albums"
    )]
    pub album: Vec<String>,
    #[arg(long, value_name = "ALBUM", help = "Exclude an album ID or exact name")]
    pub exclude_album: Vec<String>,
    #[arg(
        long,
        help = "Exclude albums owned by other accounts",
        long_help = "Exclude albums owned by other accounts, including albums explicitly included with --album. Albums you own remain included when shared with others. Existing files in excluded albums are left unchanged. For removed albums, uses their last known ownership; if unknown, reports the export as incomplete. Applies only to this invocation."
    )]
    pub exclude_shared: bool,
    #[arg(
        long,
        help = "Exclude hidden albums, including the Hidden album",
        long_help = "Exclude albums hidden for this account, including the Hidden album and albums explicitly included with --album. Archived albums and individually hidden files in included albums remain included. Existing files in excluded albums are left unchanged. For removed albums, uses whether they were last seen as hidden; if unknown, reports the export as incomplete. Applies only to this invocation."
    )]
    pub exclude_hidden: bool,
    #[arg(
        long,
        help = "Take over an export from an earlier CLI or Ente Desktop, or reconnect one",
        long_help = "Take over an export made by an earlier CLI version or Ente Desktop, or reconnect an export after moving it or losing this CLI's local data. Taking over an earlier export requires filters to select exactly its recorded albums. Reconnecting checks the whole export before applying filters."
    )]
    pub adopt: bool,
    #[arg(
        long,
        help = "Share originals across albums using hard links",
        long_help = "Share originals across albums using hard links. Replace unchanged copies in selected albums with links, reusing originals elsewhere in this export, including unselected albums and Trash. Linked files share contents, timestamps and permissions. Later runs without this flag keep existing links. Requires a filesystem that supports hard links. Otherwise, omit this flag to use copies."
    )]
    pub hardlinks: bool,
    #[arg(
        long,
        short = 'j',
        value_name = "N",
        default_value = "16",
        help = "Maximum number of files processed concurrently"
    )]
    pub jobs: NonZeroUsize,
    #[arg(value_name = "DESTINATION", help = "Directory for the Photos export")]
    pub destination: PathBuf,
}

#[derive(Subcommand)]
pub enum LockerCommand {
    #[command(
        about = "Show Locker usage and limits",
        after_long_help = "Requires a Locker login and network access.
On a family plan, see your own usage alongside the shared totals and limits.

With --json, storage values are in bytes.
isPaid and isFamily indicate a paid plan and a family plan respectively.
userFileCount and userStorage are yours.
usedFileCount and usedStorage count toward the plan's fileLimit and storageLimit.
remainingFileCount and remainingStorage are what's left on the plan."
    )]
    Usage,
    #[command(about = "Make an authenticated API request", after_help = API_HELP)]
    Api(ApiArgs),
}

#[derive(Args)]
pub struct LoginArgs {
    #[arg(
        long = "account",
        value_name = "NAME",
        help = "Local account name; creates an entry if it does not exist"
    )]
    pub name: Option<String>,
    #[arg(long, help = "Email address to log in with")]
    pub email: Option<String>,
    #[arg(long, value_enum, help = "App to log in to")]
    pub app: App,
    #[arg(
        long,
        help = "Ente server; defaults to the saved account's server or api.ente.com"
    )]
    pub host: Option<String>,
    #[arg(
        long,
        help = "Read login credentials as JSON from this file, or from stdin with -"
    )]
    pub input: Option<PathBuf>,
}

#[derive(Args)]
pub struct CreateArgs {
    #[arg(
        long = "account",
        value_name = "NAME",
        help = "Local name for the new account; defaults to its email"
    )]
    pub name: Option<String>,
    #[arg(long, help = "Email address for the new account")]
    pub email: Option<String>,
    #[arg(long, value_enum, default_value = "photos", help = "App to log in to")]
    pub app: App,
    #[arg(long, help = "Ente server; defaults to api.ente.com")]
    pub host: Option<String>,
    #[arg(
        long,
        value_name = "PATH|-",
        help = "Read creation credentials as JSON from a file or stdin"
    )]
    pub input: Option<PathBuf>,
    #[arg(long, help = "Accept Ente's terms and privacy policy")]
    pub accept_terms: bool,
}

#[derive(Clone, Copy, ValueEnum, Serialize)]
#[serde(rename_all = "lowercase")]
pub enum VerificationPurpose {
    Create,
    Login,
    Change,
}

const API_HELP: &str = "The response body is written unchanged, including when --json is set.";

#[derive(Args)]
pub struct ApiArgs {
    #[arg(help = "API path or URL at the selected account's server")]
    pub path: String,
    #[arg(long, default_value = "GET", help = "HTTP method")]
    pub method: String,
    #[arg(
        long,
        value_name = "NAME=VALUE",
        help = "Append a query parameter; repeat for multiple values"
    )]
    pub query: Vec<String>,
    #[arg(
        long,
        help = "Read a JSON object of headers from this file, or from stdin with -"
    )]
    pub headers: Option<PathBuf>,
    #[arg(
        long,
        help = "Read the request body from this file, or from stdin with -"
    )]
    pub body: Option<PathBuf>,
}

const ALBUM_HELP: &str = "Refreshes album metadata first; --offline reads previously synced data.
With --json, list returns an array and view returns one object.
Fields: id, name, type, visibility, ownerId (strings); updatedAt (RFC3339 timestamp string).";

#[derive(Subcommand)]
pub enum AlbumCommand {
    #[command(about = "List your albums, including shared and hidden ones")]
    #[command(after_long_help = ALBUM_HELP)]
    List(ListArgs),
    #[command(about = "Show an album")]
    #[command(after_long_help = ALBUM_HELP)]
    View {
        #[arg(help = "Album ID or exact name")]
        album: String,
    },
    #[command(about = "Review invitations to shared albums")]
    Invitation {
        #[command(subcommand)]
        command: InvitationCommand,
    },
    #[command(about = "Review uploads waiting for approval in an album")]
    Pending {
        #[command(subcommand)]
        command: PendingCommand,
    },
}

const FILE_HELP: &str = "Refreshes file metadata first; --offline reads previously synced data.
Use --album to limit the albums read. A file must match every filter you pass to list.
With --json, list returns an array and view returns one object.
Fields: id, name, type, ownerId (strings); albumIds (string array);
createdAt, updatedAt (RFC3339 timestamp strings).
Nullable fields: modifiedAt (RFC3339 string); location ({latitude, longitude}, numbers);
caption, hash, dateTime, offsetTime, visibility (strings); durationSeconds, width, height, sizeBytes (integers).
dateTime and offsetTime retain the stored metadata strings. sizeBytes is the stored size reported by the server.
A file's date is dateTime when recorded, otherwise createdAt in this computer's time zone. The date filters, --sort date and the DATE column use it.
hash comes from Ente's stored metadata. For Live Photos, it can contain the image and video hashes separated by a colon.";

#[derive(Subcommand)]
pub enum FileCommand {
    #[command(about = "List files, including shared and hidden ones")]
    #[command(after_long_help = FILE_HELP)]
    List {
        #[command(flatten)]
        query: Box<FileQuery>,
        #[command(flatten)]
        list: ListArgs,
    },
    #[command(about = "Show a file's metadata")]
    #[command(after_long_help = FILE_HELP)]
    View {
        #[arg(help = "File ID or exact name")]
        file: String,
    },
    #[command(about = "Download an original or thumbnail")]
    #[command(
        after_long_help = "Refreshes metadata and downloads to a new --output file. Requires network access. Live Photo originals are saved as ZIP archives."
    )]
    Download {
        #[arg(help = "File ID or exact name")]
        file: String,
        #[arg(long, value_name = "PATH", help = "Write to this new file")]
        output: PathBuf,
        #[arg(long, help = "Download the thumbnail instead of the original")]
        thumbnail: bool,
    },
}

const DUPLICATES_HELP: &str = "Uses the same duplicate detection and removal rules as Ente Photos.
Scans files you own in non-hidden albums you own, including Favorites and archived albums.
A file in any hidden album is omitted, even if it is also in a visible album.
Matches stored hashes; a file in several albums is counted once. Files without a hash or known group size are omitted.
Group IDs are the smallest file ID in each group, not row numbers.
Keeps a copy with a caption first, then one with an edited name or date, then the first copy in album-name order.
The retained copy is added to the other copies' albums before extra copies move to trash.
List refreshes metadata first; --offline reads a previous sync. Groups are ordered by reclaimable size.
Remove always refreshes online. Pass group IDs or --all, or omit both to select with space and enter.
Without --dry-run, removal asks for confirmation; --yes approves it and --no-input only disables prompts.
List JSON: an array of groups with id, sizeBytes, reclaimableBytes, retainedId and files.
Each file has id, name and albums (id and name). All IDs are strings; byte counts are integers.
sizeBytes is the stored encrypted size of one copy; reclaimableBytes is the total for the extra copies in the group.
Remove JSON: dryRun, groupIds, retainedIds, trashIds and reclaimableBytes.
Removal reclaimableBytes is the total for all selected groups.
With --dry-run, trashIds are planned; otherwise they were moved to trash. Preview and progress go to stderr.

Examples:
  ente photos duplicates list
  ente photos duplicates remove
  ente photos duplicates remove 1580559962386999 --dry-run
  ente photos duplicates remove 1580559962386999 --yes --no-input --json";

#[derive(Subcommand)]
pub enum DuplicatesCommand {
    #[command(about = "List duplicate groups and the copies to keep or trash", after_long_help = DUPLICATES_HELP)]
    List(ListArgs),
    #[command(about = "Select duplicate groups and move extra copies to trash", after_long_help = DUPLICATES_HELP)]
    Remove {
        #[arg(
            value_name = "GROUP",
            conflicts_with = "all",
            help = "Group IDs from duplicates list; omit to select interactively"
        )]
        groups: Vec<i64>,
        #[arg(
            long,
            help = "Select every current duplicate group, including those beyond the list limit"
        )]
        all: bool,
        #[arg(long, help = "Show the selected removal plan without changing files")]
        dry_run: bool,
        #[arg(long, help = "Approve this change without prompting")]
        yes: bool,
    },
}

const INVITATION_HELP: &str = "During the Photos trial, only internal users receive invitations.
Each command reads your current invitations and requires network access.
Use the album ID from the list to approve or reject one invitation.
Approval refreshes your albums. Add --auto-accept-future to automatically accept future albums from this inviter.
Other invitations stay pending.
Without --dry-run, approve and reject ask for confirmation. Use --yes to confirm and --no-input to disable prompts.

With --json, list returns an array with albumId, albumName, inviterId and inviterEmail.
Approve and reject return one object with dryRun, action (approve or reject), albumId, inviterId and autoAcceptFuture.
autoAcceptFuture shows whether you passed --auto-accept-future.
All IDs are strings.

Examples:
  ente photos album invitation list
  ente photos album invitation approve 1580559962386999 --dry-run
  ente photos album invitation approve 1580559962386999 --auto-accept-future
  ente photos album invitation reject 1580559962386999 --yes --no-input --json";

#[derive(Subcommand)]
pub enum InvitationCommand {
    #[command(about = "List pending album invitations", after_long_help = INVITATION_HELP)]
    List(ListArgs),
    #[command(about = "Approve an album invitation", after_long_help = INVITATION_HELP)]
    Approve {
        #[command(flatten)]
        invitation: InvitationArgs,
        #[arg(long, help = "Automatically accept future albums from this inviter")]
        auto_accept_future: bool,
    },
    #[command(about = "Reject an album invitation", after_long_help = INVITATION_HELP)]
    Reject(InvitationArgs),
}

#[derive(Args)]
pub struct InvitationArgs {
    #[arg(
        value_name = "ALBUM_ID",
        value_parser = clap::value_parser!(i64).range(1..),
        help = "Album ID from photos album invitation list"
    )]
    pub album_id: i64,
    #[arg(long, help = "Preview the decision without sending it")]
    pub dry_run: bool,
    #[arg(long, help = "Approve this change without prompting")]
    pub yes: bool,
}

const PENDING_HELP: &str = "Reviews the files that guests added through a public link with Require approval on, as Review uploads in the Ente Photos app does.
Only the album's owner and admins can review; in other albums the list is empty.
Reads the current uploads from the server each time; requires network access. The album is an ID or exact name.
List shows the newest upload first. Approved files join the album for everyone. Rejected files stay out of it and move to the album owner's trash.
Pass file IDs or --all, or omit both to select with space and enter.
Without --dry-run, approve and reject ask for confirmation; --yes approves it and --no-input only disables prompts.
An upload that cannot be decrypted is reported on stderr with its ID and makes list exit with an error; review it by ID.
List JSON: an array with the fields of file list; albumIds contains the album being reviewed.
Approve and reject JSON: dryRun, action (approve or reject), albumId and fileIds. All IDs are strings.
fileIds are the selected uploads. The selection goes to stderr.

Examples:
  ente photos album pending list Holidays
  ente photos album pending approve Holidays
  ente photos album pending approve Holidays 1580559962386999 --dry-run
  ente photos album pending reject Holidays 1580559962386999 --yes --no-input --json";

#[derive(Subcommand)]
pub enum PendingCommand {
    #[command(about = "List the uploads waiting for approval, newest first", after_long_help = PENDING_HELP)]
    List {
        #[arg(help = "Album ID or exact name")]
        album: String,
        #[command(flatten)]
        list: ListArgs,
    },
    #[command(about = "Add pending uploads to the album", after_long_help = PENDING_HELP)]
    Approve(PendingReviewArgs),
    #[command(about = "Keep pending uploads out of the album", after_long_help = PENDING_HELP)]
    Reject(PendingReviewArgs),
}

#[derive(Args)]
pub struct PendingReviewArgs {
    #[arg(help = "Album ID or exact name")]
    pub album: String,
    #[arg(
        value_name = "FILE",
        conflicts_with = "all",
        help = "File IDs from pending list; omit to select interactively"
    )]
    pub files: Vec<i64>,
    #[arg(
        long,
        help = "Select every upload waiting for approval, including those beyond the list limit"
    )]
    pub all: bool,
    #[arg(long, help = "Show the selected uploads without changing them")]
    pub dry_run: bool,
    #[arg(long, help = "Approve this change without prompting")]
    pub yes: bool,
}

#[derive(Args)]
pub struct FileQuery {
    #[arg(
        long = "type",
        value_enum,
        value_name = "TYPE",
        help = "Include files of this type; repeat for multiple types"
    )]
    pub types: Vec<FileType>,
    #[arg(
        long,
        value_name = "WHEN",
        value_parser = crate::dates::parse_photo_time,
        help = "Include files dated on or after this date or time",
        long_help = "Include files dated on or after this date or time. Accepts a date such as 2024-06-01, a date and time such as 2024-06-01T10:00, or RFC3339 with a timezone, which is read in this computer's time zone. Compares the file's date."
    )]
    pub since: Option<i64>,
    #[arg(
        long,
        value_name = "WHEN",
        value_parser = crate::dates::parse_photo_time,
        help = "Include files dated before this date or time",
        long_help = "Include files dated before this date or time. Accepts a date such as 2024-06-01, a date and time such as 2024-06-01T10:00, or RFC3339 with a timezone, which is read in this computer's time zone. Compares the file's date."
    )]
    pub before: Option<i64>,
    #[arg(
        long,
        value_parser = clap::value_parser!(u16).range(1..=9999),
        help = "Include files from this year, e.g. 2024"
    )]
    pub year: Option<u16>,
    #[arg(
        long,
        value_parser = clap::value_parser!(u8).range(1..=12),
        help = "Include files from this month of the year (1 to 12)"
    )]
    pub month: Option<u8>,
    #[arg(
        long,
        value_parser = clap::value_parser!(u8).range(1..=31),
        help = "Include files from this day of the month (1 to 31)"
    )]
    pub day: Option<u8>,
    #[arg(
        long,
        value_name = "TEXT",
        value_parser = nonempty_search,
        help = "Find files by words in their name or caption",
        long_help = "Find files where every word of TEXT occurs in either the name or the caption, ignoring case. Quote text containing spaces."
    )]
    pub search: Option<String>,
    #[arg(long, help = "Include only files without a location")]
    pub no_location: bool,
    #[arg(
        long,
        value_name = "TEXT",
        value_parser = nonempty_search,
        help = "Include files taken in a city whose name contains TEXT",
        long_help = "Include files taken in a city whose name contains TEXT, ignoring case and accent marks. If one of the cities `place list` shows for the same --album is named exactly TEXT, only cities with that name match. Type letters such as ł or ø as `place list` shows them. Downloads location data on first use; see `place list --help`."
    )]
    pub place: Option<String>,
    #[arg(
        long,
        value_name = "COUNTRY",
        value_parser = nonempty_search,
        help = "Include files taken in a country, given by code or name",
        long_help = "Include files taken in the country with this two-letter code, such as PT, or this full English name. UK also selects the United Kingdom (GB); an unknown two-letter code is an error. Other text includes every country whose English name contains it. Names ignore case and accent marks, and are the ones `place list --countries` shows. Downloads location data on first use; see `place list --help`."
    )]
    pub country: Option<String>,
    #[arg(
        long,
        value_name = "PERSON",
        help = "Include files of a person, given by ID or exact name",
        long_help = "Include files of the person with this ID or exact name, as `people list` shows them; hidden people can be selected too. Requires machine learning to be on for your account; see `people list --help`."
    )]
    pub person: Option<String>,
    #[arg(
        long,
        value_name = "CATEGORY",
        ignore_case = true,
        hide_possible_values = true,
        value_parser = PossibleValuesParser::new(CATEGORIES.iter().map(|category| category.title))
            .try_map(discover_category),
        help = "Include files in a Discover category, such as Screenshots",
        long_help = "Include files in a Discover category, such as Screenshots, Receipts or \"QR Codes\", ignoring case. `discover list` shows the categories that have files. Covers your own files only. Requires machine learning to be on for your account; see `discover list --help`."
    )]
    pub discover: Option<&'static Category>,
    #[arg(
        long,
        value_name = "LAT,LON",
        requires = "radius",
        allow_hyphen_values = true,
        value_parser = parse_coordinate,
        help = "Include files taken within --radius of this point",
        long_help = "Include files whose location lies within --radius of LAT,LON, given in decimal degrees such as 48.8566,2.3522. Uses the same check as location tags in the Ente apps. Files without a location are left out."
    )]
    pub near: Option<Coordinate>,
    #[arg(
        long,
        value_name = "KM",
        requires = "near",
        value_parser = parse_radius,
        help = "Distance from --near in kilometres, e.g. 10"
    )]
    pub radius: Option<f64>,
    #[arg(
        long,
        value_name = "SIZE",
        value_parser = min_file_size,
        help = "Include files of at least this size, e.g. 100MB",
        long_help = "Include files whose sizeBytes is at least SIZE. Accepts KB, MB, GB and TB, case-insensitive, using powers of 1024; fractions are allowed, such as 1.5GB. Files with an unknown size are left out."
    )]
    pub min_size: Option<u64>,
    #[arg(
        long,
        value_name = "SIZE",
        value_parser = max_file_size,
        help = "Include files of at most this size, e.g. 1.5GB",
        long_help = "Include files whose sizeBytes is at most SIZE. Accepts KB, MB, GB and TB, case-insensitive, using powers of 1024; fractions are allowed, such as 1.5GB. Files with an unknown size are left out."
    )]
    pub max_size: Option<u64>,
    #[arg(
        long,
        value_enum,
        value_name = "ORDER",
        help = "Sort by date or size instead of ID",
        long_help = "Sort by date, newest first, or by sizeBytes, largest first. Files with an unknown size sort as the smallest. Ties keep ID order."
    )]
    pub sort: Option<FileSort>,
    #[arg(long, requires = "sort", help = "Reverse the --sort order")]
    pub reverse: bool,
}

impl FileQuery {
    pub fn date(&self) -> CalendarDate {
        CalendarDate {
            year: self.year,
            month: self.month,
            day: self.day,
        }
    }
}

const PLACE_HELP: &str = "Refreshes file metadata first; --offline reads previously synced data.
Groups files by their location and lists the most files first. Files without a location,
or whose location matches no city (or with --countries, no country), are not counted.
--country uses the groups --countries shows, which can differ from a city's country:
photos in French Guiana count under France.
On first use, downloads about 7 MB of location data and keeps it in the CLI home for all accounts.
With --json, returns an array. City fields: name, country, countryCode (strings);
latitude, longitude of the city (numbers); fileCount (integer). With --countries: name, code (strings); fileCount (integer).";

#[derive(Subcommand)]
pub enum PlaceCommand {
    #[command(about = "List the cities or countries where your files were taken")]
    #[command(after_long_help = PLACE_HELP)]
    List {
        #[arg(long, help = "List countries instead of cities")]
        countries: bool,
        #[command(flatten)]
        list: ListArgs,
    },
}

const PERSON_HELP: &str = "Refreshes Photos data first; --offline reads previously synced data.
Lists the people saved in Ente Photos with the most files first, including hidden and ignored people.
Requires machine learning to be on for your account in the Ente Photos app.
A person's files are the photos and videos you assigned to them in Ente Photos, including files in hidden albums.
People with none of their files in the selected albums are left out.
With --json, returns an array. Fields: id, name (strings); hidden (boolean); fileCount (integer).

Examples:
  ente photos people list
  ente photos file list --person \"Ada Lovelace\"";

#[derive(Subcommand)]
pub enum PeopleCommand {
    #[command(about = "List people and how many files each one is in")]
    #[command(after_long_help = PERSON_HELP)]
    List(ListArgs),
}

const DISCOVER_HELP: &str = "Refreshes Photos data first; --offline reads previously synced data.
Lists the Discover categories that have files, with the most files first, as the Discover section of the Ente Photos app groups them.
Uses the machine learning results the Ente apps saved for your files.
Covers your own files, including files in hidden albums; files others share with you are not included.
Some categories leave out videos, as in the app.
Requires machine learning to be on for your account in the Ente Photos app.
With --json, returns an array. Fields: name (string); fileCount (integer).

Examples:
  ente photos discover list
  ente photos file list --discover screenshots";

#[derive(Subcommand)]
pub enum DiscoverCommand {
    #[command(about = "List Discover categories and how many files each one has")]
    #[command(after_long_help = DISCOVER_HELP)]
    List(ListArgs),
}

const SIMILAR_HELP: &str = "Refreshes Photos data first; --offline reads previously synced data.
Groups photos that look alike, as Similar images in the Ente Photos app does.
Uses the machine learning results the Ente apps saved for your files.
Covers your own photos, not videos, and leaves out any photo that is in a hidden album, as the app does.
Near-identical copies are grouped first, whoever is in them. Then each remaining photo, newest first, is grouped with the photos
within --threshold of it that show the same people. Each photo is compared with its 100 closest matches among the photos covered.
A group's distance is the largest distance from the photo it was formed around, and its tier comes from that distance:
close up to 0.001, similar up to 0.02, related above that.
Files in a group are listed favorites first, then largest first.
Requires machine learning to be on for your account in the Ente Photos app.
With --json, returns an array of groups. Fields: tier (close, similar or related); distance (number); sizeBytes (integer); files (array).
Each file has id, name, createdAt (strings); dateTime (string, null when not recorded); sizeBytes (integer, null when unknown); favorite (boolean).

Examples:
  ente photos similar list
  ente photos similar list --threshold 0.02 --sort date";

const MEMORIES_HELP: &str = "Refreshes Photos data first; --offline reads previously synced data.
Lists today's memories, as the Ente Photos app picks them for the top of its home screen: On this day, people, trips, themes and earlier years.
Each memory lists up to 20 files. --limit and --all control how many memories are listed.
Covers your files and the files others share with you, leaving out hidden and archived files.
The app remembers which memories it showed you and moves on; the CLI does not, so its picks change once a day instead.
Runs on the same day pick the same memories unless your library changes.
A file's date is dateTime when recorded, otherwise createdAt in this computer's time zone.
People and theme memories use the machine learning results the Ente apps saved for your own files.
When machine learning is off for your account, those memories are left out.
Trips use the location data that `place list` downloads on first use to tell homes, countries and cities apart.
With --json, returns an array of memories. Fields: title, type (strings); files (array).
type is onThisDay, people, trip, theme, time or yearsAgo.
Each file has id, name, createdAt (strings); dateTime (string, null when not recorded).

Examples:
  ente photos memories list
  ente photos memories list --json";

#[derive(Subcommand)]
pub enum MemoriesCommand {
    #[command(about = "List today's memories and their files")]
    #[command(after_long_help = MEMORIES_HELP)]
    List(ListArgs),
}

const REWIND_HELP: &str = "Refreshes Photos data first; --offline reads previously synced data.
Reports the statistics and photo picks behind Ente Rewind, the yearly recap in the Ente Photos app, for one year of your own files.
A file's date is dateTime when recorded, otherwise createdAt in this computer's time zone.
A chapter appears only when the year has enough photos for it, as in the app. Picks leave out hidden and archived files.
Color, the people chapters and some badges use the machine learning results the Ente apps saved for your files.
When machine learning is off for your account, those chapters are left out.
Places and tour use the location data that `place list` downloads on first use.
With --json, returns an object. Fields: year (integer); mlCoveragePercent (integer, null without machine learning data); chapters (object).
mlCoveragePercent is the percentage of the year's photos and videos that have both face and CLIP results.
Each chapter is null when it does not appear. IDs, names and dates (YYYY-MM-DD) are strings; counts and percents are integers; fileIds lists picks, best first.
totals: files, topPercent (null for smaller libraries), fileIds.
color: color, percent, fileIds.
places: distanceKm, cities (name, country, fileCount, fileIds).
spots: spotCount, fileCount, fileIds.
busiestDay: date, fileCount, fileIds.
favorites: fileCount, fileIds.
weeklyHabit: weekday (monday to sunday), hour, percent, hourFileIds, fileIds.
badge: id, value (null when the badge has no number).
scrapbook, finale: fileIds.
tour: cityCount, countryCount, stops (city, countryCode, date, fileCount).
peopleRace: people (personId, name, fileCount, monthlyCounts, faceIds, fileIds).
newFaces: count, faces (personId, name, faceIds, fileIds).

Examples:
  ente photos rewind
  ente photos rewind --year 2025 --json";

#[derive(Args)]
pub struct RewindArgs {
    #[arg(
        long,
        value_name = "YEAR",
        value_parser = clap::value_parser!(i32).range(1..=9998),
        help = "Year to summarize; defaults to the current year, or the previous year until January 17"
    )]
    pub year: Option<i32>,
}

#[derive(Subcommand)]
pub enum SimilarCommand {
    #[command(about = "List groups of similar photos")]
    #[command(after_long_help = SIMILAR_HELP)]
    List(SimilarListArgs),
}

#[derive(Args)]
pub struct SimilarListArgs {
    #[arg(
        long,
        value_name = "DISTANCE",
        default_value_t = DEFAULT_DISTANCE,
        value_parser = similar_distance,
        help = "Largest distance from the photo a group is formed around, from 0.01 to 0.15; lower values mean a closer match"
    )]
    pub threshold: f64,
    #[arg(
        long,
        help = "Compare every pair of photos instead of using the faster approximate search"
    )]
    pub exact: bool,
    #[arg(
        long,
        value_enum,
        value_name = "ORDER",
        default_value_t = SimilarSort::Size,
        help = "Sort groups by total size, newest photo or number of photos"
    )]
    pub sort: SimilarSort,
    #[command(flatten)]
    pub list: ListArgs,
}

#[derive(Clone, Copy, ValueEnum)]
pub enum SimilarSort {
    Size,
    Date,
    Count,
}

const ML_EXPORT_HELP: &str = "Refreshes Photos data first; --offline reads previously synced data.
Writes the machine learning results the Ente apps saved for your files to stdout as JSON Lines, one line per file, ordered by file ID.
Covers your own files, including files in hidden albums; files others share with you are not included.
A file has a line when it has face or CLIP results or people assigned to it.
Requires machine learning to be on for your account in the Ente Photos app.
Each line has fileId (string); people (array); faces (array, null when the file has no usable face results).
A person has id, name (strings); hidden (boolean), as in `people list`. people lists the named people assigned to the file.
A face has faceId (string); person (null without a named person); box (x, y, width, height); landmarks (array of x, y); score, blur (numbers).
Box and landmark coordinates are fractions of the image width and height.
With --embeddings, each face also has embedding, and each line has clip, an object with embedding, or null without CLIP results.
An embedding is an object with scale (number) and values (integers from -127 to 127); each value times scale approximates the original.
With --embedding-format float32, it is an array of numbers, the values the Ente apps stored.

Examples:
  ente photos ml export > ml.jsonl
  ente photos ml export --album Holidays --embeddings > holidays.jsonl";

#[derive(Subcommand)]
pub enum MlCommand {
    #[command(about = "Write faces, people and embeddings as JSON Lines")]
    #[command(after_long_help = ML_EXPORT_HELP)]
    Export(MlExportArgs),
}

#[derive(Args)]
pub struct MlExportArgs {
    #[arg(long, help = "Include face and CLIP embeddings")]
    pub embeddings: bool,
    #[arg(
        long,
        value_enum,
        value_name = "FORMAT",
        requires = "embeddings",
        default_value_t = EmbeddingFormat::Int8,
        help = "Write embeddings as int8, or as float32 for the stored values"
    )]
    pub embedding_format: EmbeddingFormat,
}

#[derive(Clone, Copy, ValueEnum)]
pub enum EmbeddingFormat {
    Int8,
    Float32,
}

fn similar_distance(input: &str) -> Result<f64, String> {
    let distance: f64 = input
        .parse()
        .map_err(|_| format!("{input:?} is not a number"))?;
    if DISTANCE_RANGE.contains(&distance) {
        Ok(distance)
    } else {
        Err(format!(
            "choose a distance from {} to {}",
            DISTANCE_RANGE.start(),
            DISTANCE_RANGE.end()
        ))
    }
}

fn discover_category(name: String) -> Result<&'static Category, String> {
    CATEGORIES
        .iter()
        .find(|category| category.title.eq_ignore_ascii_case(&name))
        .ok_or_else(|| format!("unknown Discover category {name:?}"))
}

#[derive(Clone, Copy, ValueEnum)]
pub enum FileType {
    Image,
    Video,
    #[value(name = "livephoto")]
    LivePhoto,
}

#[derive(Clone, Copy, ValueEnum)]
pub enum FileSort {
    Date,
    Size,
}

fn nonempty_search(text: &str) -> Result<String, String> {
    if text.trim().is_empty() {
        Err("supply search text".into())
    } else {
        Ok(text.to_owned())
    }
}

fn parse_coordinate(input: &str) -> Result<Coordinate, String> {
    const HINT: &str = "use LAT,LON in decimal degrees, such as 48.8566,2.3522";
    let (latitude, longitude) = input.split_once(',').ok_or(HINT)?;
    let degrees = |part: &str| part.trim().parse::<f64>().map_err(|_| HINT);
    let coordinate = Coordinate::new(degrees(latitude)?, degrees(longitude)?);
    if coordinate.is_valid() {
        Ok(coordinate)
    } else {
        Err("latitude must be between -90 and 90 and longitude between -180 and 180".into())
    }
}

fn parse_radius(input: &str) -> Result<f64, String> {
    match input.parse::<f64>() {
        Ok(radius) if radius.is_finite() && radius > 0.0 => Ok(radius),
        _ => Err("use a distance in kilometres greater than zero, such as 10".into()),
    }
}

fn min_file_size(input: &str) -> Result<u64, String> {
    crate::sizes::parse_size(input).map(|bytes| bytes.ceil() as u64)
}

fn max_file_size(input: &str) -> Result<u64, String> {
    crate::sizes::parse_size(input).map(|bytes| bytes as u64)
}

const ACCOUNT_HELP: &str = "Reads accounts stored on this device without network access.
With --json, list returns an array and view returns one object.
Fields: id, name, email, host (strings); apps (string array); selected (boolean).";

#[derive(Subcommand)]
pub enum AccountCommand {
    #[command(
        about = "Log an account into an app",
        after_long_help = "An existing name requires matching credentials; a new name creates a local entry.
Omit --account to use the selected account, or the only saved account.
With no saved accounts, creates an entry named after the authenticated email.
With several accounts and none selected, supply --account or use account switch.
A new entry becomes selected; logging into an existing entry keeps the selection.

Non-interactive login reads JSON from --input:
  {\"email\": \"...\", \"password\": \"...\", \"otp\": \"123456\", \"totp\": \"654321\"}

All fields are strings. Supply password and email; --email can supply the email instead.
Supply otp (email code) or totp (authenticator code) only when required.
Request an email code with account request-otp --email EMAIL --app APP --purpose login [--host URL].
Use the same email, app and server as login.
With --no-input, supply credentials through --input PATH or --input -.
For unattended vault access, set ENTE_CLI_VAULT_KEY (see vault --help).
JSON fields: account (the fields of account view), app (string).

Examples:
  ente account login --app photos
  ente account login --app auth --account personal"
    )]
    Login(LoginArgs),
    #[command(
        about = "Request an email verification code",
        after_long_help = "Requests one email and returns; success means the server accepted the request.
Use the same email, app and server when completing creation, login or an email change.
Defaults to creation; use --purpose login for an existing account,
or --purpose change with the new address for account change-email.
JSON fields: email, host, app, purpose (strings)."
    )]
    RequestOtp {
        #[arg(long, help = "Email address to verify")]
        email: Option<String>,
        #[arg(
            long,
            value_enum,
            default_value = "photos",
            help = "App requesting verification"
        )]
        app: App,
        #[arg(long, help = "Ente server; defaults to api.ente.com")]
        host: Option<String>,
        #[arg(
            long,
            value_enum,
            default_value = "create",
            help = "Reason for verification"
        )]
        purpose: VerificationPurpose,
    },
    #[command(
        about = "Create an Ente account",
        after_long_help = "Creates and selects a new account, named after its email unless --account is supplied.
Prompts for email, consent, verification code and password.
Unattended creation requires --accept-terms and --input with email, password and otp strings.
--email can supply the email instead.
Request the code first with account request-otp --email EMAIL [--app APP] [--host URL], using the same app and server as creation.
Repeating an unfinished creation resumes with its saved keys and the same password.
Terms: https://ente.io/terms  Privacy: https://ente.io/privacy
Print the recovery key later with account recovery-key.
JSON fields: account (the fields of account view), app (string)."
    )]
    Create(CreateArgs),
    #[command(about = "List accounts on this device")]
    #[command(after_long_help = ACCOUNT_HELP)]
    List,
    #[command(about = "Show an account")]
    #[command(after_long_help = ACCOUNT_HELP)]
    View {
        #[arg(
            long = "account",
            value_name = "NAME",
            help = "Account name; defaults to the selected or only saved account"
        )]
        name: Option<String>,
    },
    #[command(about = "Print the saved API token for an account")]
    #[command(
        after_long_help = "Uses --account, otherwise the selected account, otherwise the only saved account.
With several accounts and none selected, supply --account or use account switch.
--app is required and selects that account's saved login.
Reads the saved token from the local vault without contacting the server or refreshing it.
This prints a secret and does not check whether the server still accepts it.
Plain output is padded URL-safe Base64 followed by a newline.
With --json, returns {\"token\":\"...\"}."
    )]
    Token {
        #[arg(
            long = "account",
            value_name = "NAME",
            help = "Account name; defaults to the selected or only saved account"
        )]
        name: Option<String>,
        #[arg(long, value_enum, help = "App whose token to print")]
        app: App,
    },
    #[command(
        about = "Make an account the selected one",
        after_long_help = "With --json, returns the account, with the fields of account view."
    )]
    Switch {
        #[arg(help = "Account name")]
        name: String,
    },
    #[command(
        about = "Change an account's local name",
        after_help = "With one name, renames the selected or only account. With two, renames OLD_NAME to NEW_NAME.
With --json, returns the account, with the fields of account view."
    )]
    Rename {
        #[arg(
            value_name = "NAME",
            help = "New name, or current name when supplying two names"
        )]
        name: String,
        #[arg(value_name = "NEW_NAME", help = "New local name")]
        new_name: Option<String>,
    },
    #[command(
        about = "Log out of an app, or every app when --app is omitted",
        after_long_help = "Removes the local account and its cached data after its last app login is removed.
Without --app, logs out of all this account's saved app logins on this device.
--local removes the account and its cached data without contacting the server.
JSON fields: account (the fields of account view), remoteLogout (boolean), and app (string) or, without --app, apps (string array)."
    )]
    Logout {
        #[arg(
            long = "account",
            value_name = "NAME",
            help = "Account name; defaults to the selected or only saved account"
        )]
        name: Option<String>,
        #[arg(
            long,
            value_enum,
            help = "App to log out of; defaults to every saved app"
        )]
        app: Option<App>,
        #[arg(
            long,
            conflicts_with = "app",
            help = "Forget the account on this device without logging out on the server"
        )]
        local: bool,
    },
    #[command(
        about = "List and revoke active logins",
        after_long_help = "Sessions are the logins the server accepts for one app; --app selects the app and its saved login."
    )]
    Session {
        #[command(flatten)]
        selector: AccountSelector,
        #[arg(
            long,
            global = true,
            value_enum,
            help = "Saved app login; defaults to the only app, otherwise Photos"
        )]
        app: Option<App>,
        #[command(subcommand)]
        command: SessionCommand,
    },
    #[command(
        about = "Manage authenticator protection for your Ente account",
        after_long_help = "Protects account login, separate from codes stored in Ente Auth."
    )]
    Totp {
        #[command(flatten)]
        selector: AccountSelector,
        #[arg(
            long,
            global = true,
            value_enum,
            help = "Saved app login; defaults to the only app, otherwise Photos"
        )]
        app: Option<App>,
        #[command(subcommand)]
        command: TotpCommand,
    },
    #[command(about = "Manage your referrals")]
    Referral {
        #[command(flatten)]
        selector: AccountSelector,
        #[arg(
            long,
            global = true,
            value_enum,
            help = "Saved app login; defaults to the only app, otherwise Photos"
        )]
        app: Option<App>,
        #[command(subcommand)]
        command: ReferralCommand,
    },
    #[command(
        about = "Manage your family plan",
        after_long_help = FAMILY_HELP
    )]
    Family {
        #[command(flatten)]
        selector: AccountSelector,
        #[arg(
            long,
            global = true,
            value_enum,
            help = "Saved app login; defaults to the only app, otherwise Photos"
        )]
        app: Option<App>,
        #[command(subcommand)]
        command: FamilyCommand,
    },
    #[command(
        about = "Manage email verification at login",
        after_long_help = "Email verification asks for a code sent to your email each time you log in.
Disabling it requires password login (SRP) to be set up for the account.
Requires network access."
    )]
    EmailMfa {
        #[command(flatten)]
        selector: AccountSelector,
        #[arg(
            long,
            global = true,
            value_enum,
            help = "Saved app login; defaults to the only app, otherwise Photos"
        )]
        app: Option<App>,
        #[command(subcommand)]
        command: EmailMfaCommand,
    },
    #[command(
        about = "Change your Ente account's email",
        after_long_help = "Prompts for the code sent to the new email.
Unattended changes read JSON from --input containing an otp string.
Request the code first with account request-otp --email NEW_EMAIL --purpose change --app APP --host URL,
using the same app and server as the account.
Updates the email saved on this device; the local account name is unchanged.
Requires network access. With --json, returns {\"account\": {...}}, the updated account with the fields of account view."
    )]
    ChangeEmail(ChangeEmailArgs),
    #[command(
        about = "Print the saved 24-word recovery key",
        after_long_help = "Prints a secret from the local vault without network access.
With --json, returns {\"recoveryKey\":\"...\"}."
    )]
    RecoveryKey {
        #[arg(
            long = "account",
            value_name = "NAME",
            help = "Account name; defaults to the selected or only saved account"
        )]
        name: Option<String>,
    },
    #[command(
        about = "Print your 24-word verification ID",
        after_long_help = "Prints the words derived from this account's public keys.
With --offline, uses the keys already saved on this device.
People you share with see the same words for you in the Ente apps.
With --json, returns {\"verificationId\":\"...\"}."
    )]
    VerificationId {
        #[arg(
            long = "account",
            value_name = "NAME",
            help = "Account name; defaults to the selected or only saved account"
        )]
        name: Option<String>,
    },
}

const SESSION_HELP: &str = "Requires network access. The session of this CLI's saved login is marked current.
Device, user agent and IP come from a recent request made with that session.
List JSON returns an array: id, device, userAgent, ip (strings); current (boolean); createdAt, lastUsedAt (RFC3339).
Revoke logs that session out on the server and asks for confirmation; --yes approves it and --no-input only disables prompts.
The current session cannot be revoked; use account logout instead.
Revoke JSON returns app and session, with the revoked session's list fields.

Examples:
  ente account session list --app photos
  ente account session revoke th:UNhY4JhezH9gQYqvDMWrWH9CwlcKiECVqejMrND2VFw --yes --no-input --json";

#[derive(Subcommand)]
pub enum SessionCommand {
    #[command(about = "List active sessions, most recently used first", after_long_help = SESSION_HELP)]
    List(ListArgs),
    #[command(about = "Log a session out on the server", after_long_help = SESSION_HELP)]
    Revoke {
        #[arg(value_name = "ID", help = "Session ID from account session list")]
        id: String,
        #[arg(long, help = "Approve this change without prompting")]
        yes: bool,
    },
}

#[derive(Subcommand)]
pub enum TotpCommand {
    #[command(
        about = "Print a new authenticator setup secret",
        after_long_help = "Requires network access. The secret expires after ten minutes.
Add it to your authenticator, then run account totp enable --input PATH|- with secret and totp strings.
JSON field: secret (string)."
    )]
    Setup,
    #[command(
        about = "Confirm and enable authenticator protection",
        after_long_help = "Without --input, creates a setup secret and prompts for an authenticator code.
With --input, reads JSON containing secret from account totp setup and totp from your authenticator.
Requires network access. If confirmation is interrupted, run account totp status.
Verifying an authenticator code requires your computer's date and time to be correct.
JSON field: totpEnabled (boolean)."
    )]
    Enable {
        #[arg(
            long,
            value_name = "PATH|-",
            help = "Read secret and totp strings as JSON from a file or stdin"
        )]
        input: Option<PathBuf>,
    },
    #[command(
        about = "Show whether authenticator protection is enabled",
        after_long_help = "Checks the current setting on the server; requires network access.
JSON field: totpEnabled (boolean)."
    )]
    Status,
    #[command(
        about = "Disable authenticator protection",
        after_long_help = "Login no longer asks for an authenticator code. Requires network access.
Asks for confirmation; --no-input requires --yes.
To protect login again, run account totp enable with a new secret.
JSON field: totpEnabled (boolean)."
    )]
    Disable {
        #[arg(long, help = "Approve this change without prompting")]
        yes: bool,
    },
}

#[derive(Subcommand)]
pub enum EmailMfaCommand {
    #[command(
        about = "Show whether email verification is enabled",
        after_long_help = "Checks the current setting on the server.
JSON field: emailMfaEnabled (boolean)."
    )]
    Status,
    #[command(
        about = "Require an email code at every login",
        after_long_help = "JSON field: emailMfaEnabled (boolean)."
    )]
    Enable,
    #[command(
        about = "Stop asking for an email code at login",
        after_long_help = "Asks for confirmation; --no-input requires --yes.
Accounts without password login (SRP) are first asked for the password to set it up;
ENTE_CLI_PASSWORD supplies it, and --no-input requires it.
JSON field: emailMfaEnabled (boolean)."
    )]
    Disable {
        #[arg(long, help = "Approve this change without prompting")]
        yes: bool,
    },
}

#[derive(Args)]
pub struct ChangeEmailArgs {
    #[command(flatten)]
    pub selector: AccountSelector,
    #[arg(
        long,
        value_enum,
        help = "Saved app login; defaults to the only app, otherwise Photos"
    )]
    pub app: Option<App>,
    #[arg(long, help = "New email address")]
    pub email: Option<String>,
    #[arg(
        long,
        value_name = "PATH|-",
        help = "Read the otp string as JSON from a file or stdin"
    )]
    pub input: Option<PathBuf>,
}

const FAMILY_HELP: &str = "A family shares the admin's paid plan with up to five other Ente accounts.
All family commands require network access. MEMBER is an ID or email from family view.
Every command except leave prints the family afterwards, like family view.
Removing a member or leaving asks for confirmation; --yes approves it and --no-input only disables prompts.";

const FAMILY_VIEW_HELP: &str =
    "With --json, the result is null outside a family. Storage values are in bytes.
usedStorage, storageLimit and remainingStorage cover the whole family.
The family total and each member's usedStorage include Locker storage.
The result also includes expiresAt (RFC3339) and members.
Each member has id, email, status (admin, member or invited), admin, usedStorage
and storageLimit (null without a cap).

Examples:
  ente account family create
  ente account family member add bob@example.com
  ente account family member set-limit bob@example.com --storage 100GB
  ente account family member remove bob@example.com --yes";

#[derive(Subcommand)]
pub enum ReferralCommand {
    #[command(
        about = "Show your referral code, status and bonus storage",
        after_long_help = "Includes referral counts and claim eligibility. Requires network access.
With --json, earnedStorage is your total referral bonus in bytes.
When the server reports a cap, usableStorage is how much counts toward your plan.
The result also includes code, isEnabled, enableApplyCode, refCount, refUpgradeCount
and hasAppliedCode. Code owners also see remainingCodeChangeAttempts when available."
    )]
    View,
    #[command(
        about = "Change your referral code (4 to 20 letters or digits)",
        after_long_help = "Only the family admin can change a shared code. Changes are limited; account referral view shows how many are left.
Asks for confirmation; --no-input requires --yes.
With --json, returns code."
    )]
    Change {
        #[arg(help = "New referral code")]
        code: String,
        #[arg(long, help = "Approve this change without prompting")]
        yes: bool,
    },
    #[command(
        about = "Apply another person's referral code to your account",
        after_long_help = "Applying a code cannot be undone.
Asks for confirmation; --no-input requires --yes.
With --json, returns claimed."
    )]
    Claim {
        #[arg(help = "Referral code you received")]
        code: String,
        #[arg(long, help = "Approve this change without prompting")]
        yes: bool,
    },
}

#[derive(Subcommand)]
pub enum FamilyCommand {
    #[command(about = "Show the family's storage and members", after_long_help = FAMILY_VIEW_HELP)]
    View,
    #[command(
        about = "Start a family on your paid plan",
        after_long_help = "Makes this account the family admin. Running it again changes nothing."
    )]
    Create,
    #[command(
        about = "Leave the family you joined",
        after_long_help = "Your account returns to its own plan. The admin cannot leave their family.
JSON: {\"left\": true}."
    )]
    Leave {
        #[arg(long, help = "Approve this change without prompting")]
        yes: bool,
    },
    #[command(about = "Invite, remove and limit members")]
    Member {
        #[command(subcommand)]
        command: FamilyMemberCommand,
    },
}

#[derive(Subcommand)]
pub enum FamilyMemberCommand {
    #[command(
        about = "Invite an Ente account to the family",
        after_long_help = "Ente emails the invite; the member joins by accepting it.
The account must already exist and must not have a paid plan or another family.
Inviting a pending member again keeps the original invite."
    )]
    Add {
        #[arg(help = "Email address of the account to invite")]
        email: String,
    },
    #[command(
        about = "Remove a member or cancel a pending invite",
        after_long_help = "A removed member's account returns to its own plan; their data stays."
    )]
    Remove {
        #[arg(help = "Member ID or email from family view")]
        member: String,
        #[arg(long, help = "Approve this change without prompting")]
        yes: bool,
    },
    #[command(
        about = "Limit how much of the family storage a member can use",
        after_long_help = "Sizes accept KB, MB, GB and TB, case-insensitive, using powers of 1024; fractions are allowed.
The limit cannot exceed the family storage or be below what the member already uses.
--no-limit lets the member use any free family storage. Applies to members who have joined.

Example:
  ente account family member set-limit bob@example.com --storage 1.5TB",
        group = ArgGroup::new("limit").required(true)
    )]
    SetLimit {
        #[arg(help = "Member ID or email from family view")]
        member: String,
        #[arg(
            long,
            group = "limit",
            value_name = "SIZE",
            value_parser = crate::sizes::parse_storage,
            help = "Storage limit, e.g. 500GB or 1.5TB"
        )]
        storage: Option<i64>,
        #[arg(long, group = "limit", help = "Remove the member's limit")]
        no_limit: bool,
    },
}

#[derive(Subcommand)]
pub enum VaultCommand {
    #[command(about = "Work with the vault key")]
    Key {
        #[command(subcommand)]
        command: KeyCommand,
    },
}

#[derive(Subcommand)]
pub enum KeyCommand {
    #[command(about = "Print a new vault key for ENTE_CLI_VAULT_KEY")]
    Generate,
}

const ADMIN_HELP: &str =
    "Uses the selected account's server and saved login; the server grants administrator access.
Log in with: ente account login --account NAME --app photos --host URL
--account selects a saved account by name; otherwise uses the selected or sole account.
--app selects its saved login; otherwise uses the only saved app, then Photos.
With multiple apps and no Photos login, supply --app.
Changes to users require confirmation; --yes approves them, --no-input only disables prompts.
All admin commands require network access. --json prints results, not prompts or errors.";

#[derive(Subcommand)]
pub enum AdminCommand {
    #[command(about = "Inspect and manage users")]
    User {
        #[command(subcommand)]
        command: AdminUserCommand,
    },
    #[command(about = "Test server email")]
    Email {
        #[command(subcommand)]
        command: AdminEmailCommand,
    },
}

#[derive(Subcommand)]
pub enum AdminUserCommand {
    #[command(
        about = "List users",
        after_long_help = "Lists users in creation order. Fetches all users matching --since before applying --limit.
--since accepts YYYY-MM-DD (00:00 local time at the start of that date), a local time such as 2026-01-01T09:00,
or RFC3339 with a timezone.
To list only new users, pass the last createdAt you saw to --since.
JSON returns an array: id and email (strings), createdAt (RFC3339).
Requires a login less than ten minutes old.

Example:
  ente admin --account home user list --all --no-input --json"
    )]
    List {
        #[command(flatten)]
        list: ListArgs,
        #[arg(long, value_name = "WHEN", value_parser = crate::dates::parse_date, help = "Include users created strictly after this instant")]
        since: Option<i64>,
    },
    #[command(
        about = "Show a user's ID and subscription",
        after_long_help = "JSON returns id, email, createdAt and subscription.
subscription is null when unavailable. Otherwise it contains productId, storage (in bytes) and expiresAt.
IDs are strings and timestamps are RFC3339.

Example:
  ente admin --account home user view alice@example.com"
    )]
    View {
        #[arg(value_name = "USER", help = "User email or numeric ID")]
        user: String,
    },
    #[command(
        about = "Delete an account and schedule its data cleanup",
        after_long_help = "Deletes the account registered to the supplied email when the server processes the request.
Reports the deleted account's ID and whether the server cancelled the subscription.
With --json, returns user (id and email), cleanupScheduled and subscriptionCancelled.
Requires a login less than ten minutes old."
    )]
    Delete {
        #[arg(help = "Email address of the account to delete")]
        email: String,
        #[arg(long, help = "Approve this change without prompting")]
        yes: bool,
    },
    #[command(
        about = "Disable authenticator-code two-factor authentication",
        after_long_help = "Does not change passkeys.
With --json, returns user (id, email and createdAt) and totpEnabled set to false.
Requires a login less than ten minutes old."
    )]
    DisableTotp(AdminTarget),
    #[command(
        about = "Remove all of a user's passkeys",
        after_long_help = "Does not change authenticator-code two-factor authentication.
With --json, returns user (id, email and createdAt).
Requires a login less than ten minutes old."
    )]
    RemovePasskeys(AdminTarget),
    #[command(
        about = "Change a free plan's storage or expiry",
        after_long_help = "--no-limit sets 100 TB (100 × 1024^4 bytes) and expiry 100 calendar years from now.
Alternatively supply --storage, --expires or both; omitted values stay unchanged.
With neither, prompts to choose the preset or custom values. --no-input requires explicit values and --yes.
Sizes accept KB, MB, GB and TB, case-insensitive, using powers of 1024; fractions are allowed.
Dates accept YYYY-MM-DD (00:00 local time at the start of that date), a local time such as 2027-12-31T18:00,
or RFC3339 with a timezone.
Shows old and new limits before confirmation. Paid plans are rejected.
With --json, returns the updated user as in admin user view.

Example:
  ente admin --account home user update-subscription alice@example.com --no-limit"
    )]
    UpdateSubscription(SubscriptionArgs),
}

#[derive(Args)]
pub struct AdminTarget {
    #[arg(value_name = "USER", help = "User email or numeric ID")]
    pub user: String,
    #[arg(long, help = "Approve this change without prompting")]
    pub yes: bool,
}

#[derive(Args)]
pub struct SubscriptionArgs {
    #[command(flatten)]
    pub target: AdminTarget,
    #[arg(long, conflicts_with_all = ["storage", "expires"], help = "Set 100 TB of storage and another 100 years")]
    pub no_limit: bool,
    #[arg(long, value_name = "SIZE", value_parser = crate::sizes::parse_storage, help = "Storage limit, e.g. 500GB or 1.5TB")]
    pub storage: Option<i64>,
    #[arg(long, value_name = "WHEN", value_parser = crate::dates::parse_date, help = "Expiry date or timestamp")]
    pub expires: Option<i64>,
}

#[derive(Subcommand)]
pub enum AdminEmailCommand {
    #[command(
        about = "Send a fixed test message through the server",
        after_long_help = "Reports request acceptance, not delivery. An unconfigured server may accept without sending.
The server's SMTP configuration can override the supplied sender.
With --json, returns {\"to\": \"...\", \"accepted\": true}."
    )]
    Test {
        #[arg(long, help = "Recipient email")]
        to: String,
        #[arg(long, help = "Sender email")]
        from: String,
        #[arg(long, default_value = "Ente", help = "Sender name")]
        from_name: String,
    },
}

#[derive(Clone, Copy, PartialEq, Eq, PartialOrd, Ord, Serialize, Deserialize, ValueEnum)]
#[serde(rename_all = "lowercase")]
pub enum App {
    Photos,
    Locker,
    Auth,
}

impl App {
    pub fn name(self) -> &'static str {
        match self {
            Self::Photos => "photos",
            Self::Locker => "locker",
            Self::Auth => "auth",
        }
    }

    pub fn display_name(self) -> &'static str {
        match self {
            Self::Photos => "Ente Photos",
            Self::Locker => "Ente Locker",
            Self::Auth => "Ente Auth",
        }
    }

    pub fn client_package(self) -> &'static str {
        match self {
            Self::Photos => "io.ente.photos",
            Self::Locker => "io.ente.locker",
            Self::Auth => "io.ente.auth",
        }
    }
}

#[cfg(test)]
mod tests {
    use super::command;

    fn commands(command: &clap::Command, path: &str) -> Vec<(String, clap::Command)> {
        let path = format!("{path} {}", command.get_name()).trim().to_owned();
        let mut all = vec![(path.clone(), command.clone())];
        for child in command.get_subcommands() {
            all.extend(commands(child, &path));
        }
        all
    }

    #[test]
    fn account_selector() {
        let mut root = command();
        root.build();
        for (path, command) in commands(&root, "") {
            if command.has_subcommands() || path.contains(" help") {
                continue;
            }
            let selector = command
                .get_arguments()
                .any(|arg| arg.get_id() == "account" && arg.is_global_set());
            let expected = [
                "ente photos ",
                "ente locker ",
                "ente auth ",
                "ente admin ",
                "ente account totp ",
                "ente account family ",
                "ente account referral ",
                "ente account session ",
                "ente account email-mfa ",
                "ente account change-email",
            ]
            .iter()
            .any(|group| path.starts_with(group));
            assert_eq!(selector, expected, "{path}: --account selector");
        }
    }

    #[test]
    fn help_shape() {
        let mut root = command();
        root.build();
        for (path, command) in commands(&root, "") {
            let about = command
                .get_about()
                .map(ToString::to_string)
                .unwrap_or_default();
            assert!(
                !about.is_empty() && !about.ends_with('.'),
                "{path}: about {about:?}"
            );
            for arg in command.get_arguments() {
                let help = arg
                    .get_help()
                    .or(arg.get_long_help())
                    .map(ToString::to_string);
                assert!(
                    help.is_some_and(|help| !help.is_empty()),
                    "{path}: {} has no help",
                    arg.get_id()
                );
            }
            let notes = [command.get_after_help(), command.get_after_long_help()]
                .into_iter()
                .flatten()
                .map(ToString::to_string)
                .collect::<Vec<_>>()
                .join("\n");
            let Some(examples) = notes.split("Examples:\n").nth(1) else {
                continue;
            };
            assert!(
                !command.has_subcommands(),
                "{path}: group help carries examples"
            );
            for line in examples.lines().take_while(|line| !line.is_empty()) {
                assert!(line.starts_with("  ente "), "{path}: example {line:?}");
            }
        }
    }
}
