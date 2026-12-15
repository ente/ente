use std::sync::LazyLock;

use regex::Regex;

use super::Todo;

const IGNORED: &[&str] = &[
    "a",
    "an",
    "the",
    "my",
    "to",
    "do",
    "todo",
    "todos",
    "task",
    "tasks",
    "item",
    "one",
    "off",
    "as",
    "done",
    "complete",
    "completed",
    "mark",
    "finished",
    "finish",
    "tick",
    "check",
    "list",
];

pub(super) fn words(text: &str) -> Vec<String> {
    text.to_lowercase()
        .split(|c: char| !c.is_alphanumeric())
        .filter(|word| !word.is_empty())
        .map(str::to_owned)
        .collect()
}

const CHOICE_CHARS: usize = 60;

pub(crate) fn choice_label(title: &str) -> Option<String> {
    let label: String = title
        .chars()
        .map(|c| if c == '<' { '‹' } else { c })
        .filter(|c| !c.is_control())
        .take(CHOICE_CHARS)
        .collect();
    let label = label.trim();
    (!label.is_empty()).then(|| label.to_owned())
}

const FILLER: &[&str] = &[
    "i", "me", "we", "you", "it", "is", "was", "be", "been", "have", "has", "had", "just", "and",
    "or", "for", "of", "on", "in", "at", "with", "about", "from", "her", "his", "him", "their",
    "them", "our", "your", "this", "that", "up", "now", "today", "already", "can", "could",
    "would", "will", "should", "also", "then", "so", "ok", "okay", "yes", "thanks", "thank",
    "again", "please", "try", "what", "s", "ve", "m", "ll", "re", "d", "t",
];

pub(super) fn content_words(text: &str) -> Vec<String> {
    words(text)
        .into_iter()
        .filter(|word| !IGNORED.contains(&word.as_str()) && !FILLER.contains(&word.as_str()))
        .collect()
}

fn same_word(a: &str, b: &str) -> bool {
    if a == b {
        return true;
    }
    let shared = a.chars().zip(b.chars()).take_while(|(x, y)| x == y).count();
    shared >= 4 && shared + 3 >= a.chars().count().max(b.chars().count())
}

static BACKING_WORD: LazyLock<Regex> = LazyLock::new(|| {
    Regex::new(r"[\p{Alphabetic}\p{M}\p{Number}]+")
        .unwrap_or_else(|error| panic!("Invalid backing word pattern ({error})"))
});
static UNSEGMENTED_SCRIPT: LazyLock<Regex> = LazyLock::new(|| {
    Regex::new(r"[\p{Hiragana}\p{Katakana}\p{Han}\p{Thai}\p{Lao}\p{Khmer}\p{Myanmar}]")
        .unwrap_or_else(|error| panic!("Invalid script pattern ({error})"))
});

fn short_stem_matches(a: &str, b: &str) -> bool {
    let (short, long) = if a.chars().count() <= b.chars().count() {
        (a, b)
    } else {
        (b, a)
    };
    let stem = if short.chars().count() >= 4 {
        short.strip_suffix('e').unwrap_or(short)
    } else {
        short
    };
    let letters = stem.chars().count();
    letters >= 3
        && long
            .strip_prefix(stem)
            .is_some_and(|suffix| suffix.chars().count() <= 3)
}

fn backs_unsegmented_word(word: &str, text: &str) -> bool {
    let letters: Vec<_> = word.chars().collect();
    let [first, ..] = letters.as_slice() else {
        return false;
    };
    if letters.len() == 1 {
        return text.contains(*first);
    }
    let mut bigram = String::with_capacity(8);
    let matched = letters
        .windows(2)
        .filter(|pair| {
            bigram.clear();
            bigram.extend(pair.iter());
            text.contains(bigram.as_str())
        })
        .count();
    matched * 3 >= (letters.len() - 1) * 2
}

pub(super) fn backs_title(title: &str, texts: &[&str]) -> bool {
    let title = title.to_lowercase();
    let all: Vec<_> = BACKING_WORD
        .find_iter(&title)
        .map(|word| word.as_str())
        .collect();
    let content: Vec<_> = all
        .iter()
        .copied()
        .filter(|word| !is_ignored(word) && !FILLER.contains(word))
        .collect();
    let words = if content.is_empty() { &all } else { &content };
    let said: Vec<_> = texts.iter().map(|text| text.to_lowercase()).collect();
    let said_words: Vec<_> = said
        .iter()
        .flat_map(|text| BACKING_WORD.find_iter(text).map(|word| word.as_str()))
        .collect();
    !words.is_empty()
        && words.iter().all(|word| {
            if UNSEGMENTED_SCRIPT.is_match(word) {
                said.iter().any(|text| backs_unsegmented_word(word, text))
            } else {
                said_words
                    .iter()
                    .any(|other| same_word(word, other) || short_stem_matches(word, other))
            }
        })
}

fn without_time_words(words: &[String]) -> Vec<&str> {
    words
        .iter()
        .map(String::as_str)
        .filter(|word| !super::timing::is_time_word(word))
        .collect()
}

fn matches_word(word: &str, words: &[String]) -> bool {
    words.iter().any(|other| same_word(word, other))
}

fn completion_score<'a>(
    title: &str,
    text: &str,
    said: &[String],
    said_without_time: &[&'a str],
) -> (u8, Vec<&'a str>) {
    let title_words = content_words(title);
    let level = if !title_words.is_empty()
        && title_words.iter().all(|word| matches_word(word, said))
        && super::refine::says_task_numbers(title, text)
    {
        2
    } else {
        u8::from(super::refine::names_task(title, text))
    };
    let hits = said_without_time
        .iter()
        .copied()
        .filter(|word| matches_word(word, &title_words))
        .collect();
    (level, hits)
}

pub(super) fn completion_rivals(
    picked: &Todo,
    todos: &[Todo],
    user_text: &str,
    without_save_titles: &str,
) -> (bool, Vec<Todo>) {
    let said = content_words(user_text);
    let other_said = content_words(without_save_titles);
    let said_without_time = without_time_words(&said);
    let other_said_without_time = without_time_words(&other_said);
    let (level, hits) = completion_score(&picked.title, user_text, &said, &said_without_time);
    let rivals = todos
        .iter()
        .filter(|other| other.is_open() && other.id != picked.id)
        .filter(|other| {
            let (other_level, other_hits) = completion_score(
                &other.title,
                without_save_titles,
                &other_said,
                &other_said_without_time,
            );
            if level == 0 {
                return !other_hits.is_empty();
            }
            let overlap = other_hits.iter().any(|word| hits.contains(word));
            let strict_subset = other_hits.iter().all(|word| hits.contains(word))
                && hits.iter().any(|word| !other_hits.contains(word));
            overlap && other_level >= level && !strict_subset
        })
        .cloned()
        .collect();
    (level > 0, rivals)
}

pub(super) fn names_shown_task(
    picked: &Todo,
    todos: &[Todo],
    initial_todo_count: usize,
    shown: &[uuid::Uuid],
    text: &str,
) -> bool {
    if !shown.contains(&picked.id) {
        return false;
    }
    let said = content_words(text);
    let said = without_time_words(&said);
    let title = content_words(&picked.title);
    if !said.iter().all(|word| matches_word(word, &title)) {
        return false;
    }
    let other_titles: Vec<_> = todos
        .iter()
        .filter(|todo| todo.id != picked.id && shown.contains(&todo.id))
        .flat_map(|todo| content_words(&todo.title))
        .collect();
    said.iter()
        .any(|word| !super::refine::is_position_word(word) && !matches_word(word, &other_titles))
        && !todos[..initial_todo_count]
            .iter()
            .filter(|todo| todo.is_open() && !shown.contains(&todo.id))
            .flat_map(|todo| content_words(&todo.title))
            .any(|word| said.iter().any(|said| same_word(said, &word)))
}

pub(crate) fn mentions_task(title: &str, text: &str, skip: &dyn Fn(&str) -> bool) -> bool {
    let title = content_words(title);
    let rest = usize::from(title.len() > 1);
    let mut distinctive: Vec<_> = title.iter().skip(rest).filter(|word| !skip(word)).collect();
    if distinctive.is_empty() {
        distinctive = title.iter().take(1).filter(|word| !skip(word)).collect();
    }
    let text: Vec<_> = content_words(text)
        .into_iter()
        .filter(|word| !skip(word))
        .collect();
    !distinctive.is_empty()
        && distinctive
            .iter()
            .all(|word| text.iter().any(|other| same_word(word, other)))
}

pub(crate) fn spells_out(title: &str, text: &str) -> bool {
    let text = words(text);
    let title: Vec<_> = words(title)
        .into_iter()
        .filter(|word| !is_ignored(word))
        .collect();
    !title.is_empty()
        && title
            .iter()
            .all(|word| text.iter().any(|other| same_word(word, other)))
}

const REFERRING: &[&str] = &[
    "it", "that", "this", "them", "those", "these", "one", "ones",
];

pub fn names_another(task: &str, text: &str) -> bool {
    let said: Vec<_> = content_words(text)
        .into_iter()
        .filter(|word| !super::timing::mentions_time(word))
        .collect();
    !said.is_empty()
        && !words(text)
            .iter()
            .any(|word| REFERRING.contains(&word.as_str()))
        && !content_words(task)
            .iter()
            .any(|word| said.iter().any(|other| same_word(word, other)))
}

const RETRY: &[&str] = &[
    "can", "could", "you", "please", "try", "retry", "that", "it", "again", "once", "more",
];

pub fn asks_again(text: &str) -> bool {
    let words = words(text);
    words.iter().all(|word| RETRY.contains(&word.as_str()))
        && words.iter().any(|word| word == "again" || word == "retry")
}

pub(super) fn asks_for_repeat(text: &str) -> bool {
    if asks_again(text) {
        return false;
    }
    let words = words(text);
    words
        .iter()
        .any(|word| matches!(word.as_str(), "another" | "again" | "twice"))
        || words.windows(2).any(|pair| pair == ["one", "more"])
}

pub(super) fn save_key(title: &str, due_at_ms: Option<i64>) -> (Vec<String>, Option<i64>) {
    (words(title), due_at_ms)
}

pub(crate) fn is_ignored(word: &str) -> bool {
    IGNORED.contains(&word)
}

pub(crate) fn has_search_words(query: &str) -> bool {
    let words = words(query);
    words != ["to", "dos"] && words.iter().any(|word| !is_ignored(word))
}

pub(super) struct CommandClause<'a> {
    text: &'a str,
    pub words: Vec<String>,
    pub in_title: bool,
}

const UNSUPPORTED_COMMANDS: &[&str] = &[
    "edit",
    "delete",
    "remove",
    "reschedule",
    "rename",
    "move",
    "change",
];

pub(super) fn command_clauses<'a>(text: &'a str, todos: &[Todo]) -> Vec<CommandClause<'a>> {
    let mut clauses = Vec::new();
    let mut push = |start, end, words: &mut Vec<String>| {
        clauses.push((
            start,
            end,
            std::mem::take(words)
                .into_iter()
                .skip_while(|word| {
                    matches!(
                        word.as_str(),
                        "please" | "can" | "could" | "would" | "you" | "also"
                    )
                })
                .collect::<Vec<_>>(),
        ));
    };
    let mut start = 0;
    let mut word_start = None;
    let mut words = Vec::new();
    let mut tokens = Vec::new();
    let mut quote = None;
    for (index, c) in text
        .char_indices()
        .chain(std::iter::once((text.len(), ' ')))
    {
        if let Some(end) = quote {
            if c == end {
                quote = None;
            }
            continue;
        }
        if c.is_alphanumeric() || c == '\'' && word_start.is_some() {
            word_start.get_or_insert(index);
            continue;
        }
        if let Some(at) = word_start.take() {
            let word = text[at..index].to_lowercase();
            tokens.extend(self::words(&word).into_iter().map(|word| (at, index, word)));
            if matches!(word.as_str(), "and" | "then" | "but") {
                if word != "and" {
                    tokens.push((at, index, String::new()));
                }
                push(start, at, &mut words);
                start = index;
            } else {
                words.push(word);
            }
        }
        if matches!(c, '"' | '“' | '‘' | '\'') {
            quote = Some(match c {
                '“' => '”',
                '‘' => '’',
                _ => c,
            });
            words.push("quoted".to_owned());
            tokens.push((index, index + c.len_utf8(), String::new()));
        } else if matches!(c, ';' | '\n') {
            if c == ';' || tokens.last().is_none_or(|(_, _, word)| word != "and") {
                tokens.push((index, index + c.len_utf8(), String::new()));
            }
            push(start, index, &mut words);
            start = index + c.len_utf8();
        }
    }
    push(start, text.len(), &mut words);
    let mut named = Vec::new();
    for todo in todos {
        let name = self::words(&todo.title);
        if name.is_empty() {
            continue;
        }
        for span in tokens.windows(name.len()) {
            if name
                .iter()
                .zip(span)
                .all(|(word, (_, _, token))| word == token)
            {
                named.push((span[0].0..span[span.len() - 1].1, todo.is_open()));
            }
        }
    }
    let mut parsed = Vec::new();
    for (start, end, words) in clauses {
        let Some(command) = words.first() else {
            continue;
        };
        let clause = &text[start..end];
        let in_title = clause.to_ascii_lowercase().find(command).is_some_and(|at| {
            named.iter().any(|(range, open)| {
                range.start < start
                    && range.end >= start + at + command.len()
                    && (range.end >= end
                        || (content_words(&text[range.end..end]).is_empty()
                            && (*open || !super::timing::mentions_time(&text[range.end..end]))))
            })
        });
        parsed.push(CommandClause {
            text: clause,
            words,
            in_title,
        });
    }
    parsed
}

pub(super) fn fragment_of_named_task(title: &str, text: &str, todos: &[Todo]) -> bool {
    let fragment = words(title);
    if fragment.is_empty() {
        return false;
    }
    let said = words(text);
    todos.iter().filter(|todo| todo.is_open()).any(|todo| {
        let name = words(&todo.title);
        fragment.iter().all(|word| name.contains(word))
            && name.iter().any(|word| !fragment.contains(word))
            && said.windows(name.len()).any(|span| span == name)
    })
}

static ITEM_LINE: LazyLock<Regex> = LazyLock::new(|| {
    Regex::new(r"(?m)^[ \t]*(?:[-*+•]|[0-9]+[.)]|\([0-9]+\))[ \t]+\S")
        .unwrap_or_else(|error| panic!("Invalid item line pattern ({error})"))
});
static ITEM_SEPARATOR: LazyLock<Regex> = LazyLock::new(|| {
    Regex::new(r"(?i)[,;\r\n、，&]|\b(?:and|then)\b")
        .unwrap_or_else(|error| panic!("Invalid item separator pattern ({error})"))
});

pub(super) fn item_count(text: &str) -> usize {
    let lines = ITEM_LINE.find_iter(text).count();
    if lines >= 2 {
        return lines;
    }
    ITEM_SEPARATOR
        .split(text)
        .filter(|item| !item.trim().is_empty())
        .count()
}

pub(super) enum SaveVeto {
    PastReport,
    OtherPersonsTask,
}

pub(super) fn save_veto(text: &str) -> Option<SaveVeto> {
    let text = text.to_lowercase().replace('’', "'");
    let text = text.trim().trim_end_matches(['.', '?', '!']);
    let words: Vec<_> = text
        .split(|c: char| !c.is_alphanumeric() && c != '\'')
        .map(|word| word.trim_matches('\''))
        .filter(|word| !word.is_empty())
        .collect();
    let has = |options: &[&str]| words.iter().any(|word| options.contains(word));
    let has_phrase = |phrases: &[&[&str]]| {
        phrases
            .iter()
            .any(|phrase| words.windows(phrase.len()).any(|span| span == *phrase))
    };

    const PAST_VERBS: &[&str] = &[
        "bought",
        "called",
        "paid",
        "sent",
        "did",
        "finished",
        "went",
        "emailed",
        "booked",
        "ordered",
        "picked",
        "cleaned",
        "fixed",
        "made",
        "took",
        "talked",
        "renewed",
        "cancelled",
    ];
    let subject = match words.as_slice() {
        ["yesterday", rest @ ..] => rest,
        _ => &words,
    };
    let clause_text = text.strip_prefix("yesterday,").unwrap_or(text);
    if matches!(subject.first(), Some(&("i" | "i've")))
        && (has(&["yesterday", "already", "ago"])
            || words.windows(2).any(|pair| {
                pair[0] == "last"
                    && (matches!(pair[1], "night" | "week" | "month" | "year" | "weekend")
                        || super::timing::weekday(pair[1]).is_some())
            })
            || subject.get(1).is_some_and(|word| PAST_VERBS.contains(word)))
        && !clause_text.contains(['.', '?', '!', ';', ',', '\n', '\r'])
        && !has(&["and", "then", "also", "plus", "but"])
        && !has(&["add", "remind", "need", "must", "should", "gotta"])
        && !has_phrase(&[&["have", "to"], &["got", "to"], &["want", "to"]])
        && !has(&[
            "forgot", "meant", "missed", "not", "never", "didn't", "didnt", "haven't", "havent",
            "couldn't", "couldnt",
        ])
        && !has(&[
            "will", "i'll", "going", "gonna", "tomorrow", "tonight", "later", "next",
        ])
    {
        return Some(SaveVeto::PastReport);
    }

    const RELATIONS: &[&str] = &[
        "wife",
        "husband",
        "mom",
        "dad",
        "sister",
        "brother",
        "son",
        "daughter",
        "friend",
        "flatmate",
        "colleague",
        "boss",
    ];
    let obligation = |words: &[&str]| match words {
        ["has" | "needs", "to", verb, ..] | ["must" | "should", verb, ..] => *verb != "be",
        _ => false,
    };
    if let ["my" | "our", relation, rest @ ..] = words.as_slice()
        && RELATIONS.contains(relation)
        && !words
            .iter()
            .any(|word| matches!(word.split('\'').next(), Some("i" | "me" | "we")))
        && !has(&["add", "remind"])
        && (obligation(rest) || rest.get(1..).is_some_and(obligation))
    {
        return Some(SaveVeto::OtherPersonsTask);
    }
    None
}

pub(crate) fn unsupported_task_change(text: &str, todos: &[Todo]) -> bool {
    let clauses = command_clauses(text, todos);
    clauses.iter().enumerate().any(|(index, clause)| {
        let Some(command) = clause
            .words
            .first()
            .filter(|command| UNSUPPORTED_COMMANDS.contains(&command.as_str()))
        else {
            return false;
        };
        let Some(at) = clause.text.to_ascii_lowercase().find(command.as_str()) else {
            return true;
        };
        let target = &clause.text[at + command.len()..];
        super::refine::task_reference(target)
            || words(clause.text).iter().any(|word| {
                matches!(
                    word.as_str(),
                    "task" | "tasks" | "todo" | "todos" | "list" | "item"
                )
            })
            || todos
                .iter()
                .any(|todo| mentions_task_in_clauses(&todo.title, &clauses[index..]))
    })
}

fn mentions_task_in_clauses(title: &str, clauses: &[CommandClause<'_>]) -> bool {
    let content = content_words(title);
    let title_words = words(title);
    let mut text = String::new();
    for (index, clause) in clauses.iter().enumerate() {
        if clause.words.is_empty() {
            continue;
        }
        if index > 0
            && clause.words.first().is_some_and(|word| {
                (UNSUPPORTED_COMMANDS.contains(&word.as_str())
                    || matches!(
                        word.as_str(),
                        "add"
                            | "save"
                            | "remind"
                            | "finish"
                            | "complete"
                            | "tick"
                            | "check"
                            | "mark"
                            | "list"
                            | "show"
                    ))
                    && !title_words.iter().any(|title| same_word(title, word))
            })
        {
            break;
        }
        let words = content_words(clause.text);
        if !content
            .iter()
            .any(|word| words.iter().any(|other| same_word(word, other)))
        {
            break;
        }
        text.push_str(clause.text);
        text.push(' ');
        if mentions_task(title, &text, &|_| false) {
            return true;
        }
    }
    false
}

pub(crate) fn find_tasks<'a>(todos: &[&'a Todo], query: &str) -> Vec<&'a Todo> {
    let labelled: Vec<_> = todos
        .iter()
        .copied()
        .filter(|todo| choice_label(&todo.title).as_deref() == Some(query.trim()))
        .collect();
    if !labelled.is_empty() {
        return labelled;
    }
    let all = words(query);
    let query: Vec<_> = all
        .iter()
        .filter(|word| !IGNORED.contains(&word.as_str()))
        .cloned()
        .collect();
    if query.is_empty() {
        return Vec::new();
    }
    let exact: Vec<_> = todos
        .iter()
        .copied()
        .filter(|todo| {
            let title = words(&todo.title);
            title == all || title == query
        })
        .collect();
    if !exact.is_empty() {
        return exact;
    }
    todos
        .iter()
        .copied()
        .filter(|todo| {
            let title = words(&todo.title);
            query.iter().all(|word| {
                title
                    .iter()
                    .any(|candidate| candidate.starts_with(word.as_str()))
            })
        })
        .collect()
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn titles_are_backed_by_the_users_words() {
        for (title, text) in [
            ("Buy milk", "I'm buying milk"),
            ("Make a reservation", "I plan on making a reservation"),
            ("Check in", "I need to check in"),
            ("Do it now", "Please do it now"),
            ("买牛奶", "请提醒我买牛奶"),
            ("米", "お米を買う"),
            ("ซื้อนม", "ช่วยเตือนให้ซื้อนมด้วย"),
            ("बिजली का बिल", "बिजली का बिल भरना है"),
        ] {
            assert!(backs_title(title, &[text]), "{title:?} from {text:?}");
        }
        for (title, text) in [
            ("Buy pasta", "what's a good recipe for pasta?"),
            ("Call client 21", "call client 2"),
            ("Check in", "check the mail"),
            ("买牛奶", "牛和奶分开"),
            ("米", "水を買う"),
        ] {
            assert!(!backs_title(title, &[text]), "{title:?} from {text:?}");
        }
    }

    fn names(title: &str, text: &str) -> bool {
        mentions_task(title, text, &|_| false)
    }
    use uuid::Uuid;

    fn todo(title: &str) -> Todo {
        Todo {
            id: Uuid::new_v4(),
            title: title.into(),
            due_at_ms: None,
            completed_at_ms: None,
            created_at_ms: 0,
            updated_at_ms: 0,
            version: 1,
        }
    }

    #[test]
    fn tasks_are_found_by_title_words_or_choice_label() {
        let todos = [
            todo("Call mom"),
            todo("Call mom about the trip"),
            todo("Buy milk"),
        ];
        let titles = |query: &str| {
            find_tasks(&todos.iter().collect::<Vec<_>>(), query)
                .iter()
                .map(|t| t.title.clone())
                .collect::<Vec<_>>()
        };
        assert_eq!(titles("call mom"), ["Call mom"]);
        assert_eq!(titles("the Buy milk task"), ["Buy milk"]);
        assert_eq!(titles("mom trip"), ["Call mom about the trip"]);
        assert_eq!(titles("call"), ["Call mom", "Call mom about the trip"]);
        assert!(titles("the task").is_empty());
        assert!(titles("dentist").is_empty());

        let long = format!("Call {}", "x".repeat(100));
        let todos = [todo("Call mom"), todo(&long), todo("Fix <div> bug")];
        let todos: Vec<_> = todos.iter().collect();
        let label = choice_label(&long).unwrap();
        assert_eq!(label.chars().count(), CHOICE_CHARS);
        assert_eq!(find_tasks(&todos, &label)[0].title, long);
        assert_eq!(
            find_tasks(&todos, "Fix ‹div> bug")[0].title,
            "Fix <div> bug"
        );
        assert_eq!(choice_label(" \n "), None);
        assert!(!has_search_words("To Dos"));
        assert!(has_search_words("dos"));
        assert!(has_search_words("dos libros"));
    }

    #[test]
    fn time_qualifier_distinguishes_a_save_from_a_task_title() {
        for open in [true, false] {
            let mut task = todo("Buy milk and add eggs");
            task.completed_at_ms = (!open).then_some(1);
            let tasks = [task];
            for (suffix, in_title) in [("", true), (" please", true), (" today", open)] {
                let input = format!("Show buy milk and add eggs{suffix}");
                let clauses = command_clauses(&input, &tasks);
                assert_eq!(clauses.len(), 2);
                assert_eq!(clauses[1].text.trim(), format!("add eggs{suffix}"));
                assert_eq!(clauses[1].in_title, in_title, "{input}");
                assert_eq!(
                    super::super::follow_up::remaining_actions(&input, &tasks),
                    (!in_title, false)
                );
            }
        }
    }

    #[test]
    fn tasks_are_mentioned_by_distinctive_words() {
        assert!(names(
            "Call Vidhi about Aadhar",
            "I have talked to Vidhi for her Aadhar"
        ));
        assert!(names("Finish the report", "I finished the report"));
        assert!(names("Renew passport", "renewed my passports today"));
        assert!(names("Laundry", "Laundry's done"));
        assert!(!names("Call the bank", "I called mom"));
        assert!(!names("Call Vidhi about Aadhar", "Can you try again?"));
        assert!(!names("Buy milk", "Bought the bread"));
    }
}
