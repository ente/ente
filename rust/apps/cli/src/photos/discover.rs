use std::{
    cmp::Reverse,
    collections::{HashMap, HashSet},
};

use anyhow::{Result, ensure};
use ente_photos::{
    discover::{CATEGORIES, Category},
    files::File,
};

use crate::{
    args::ListArgs,
    output::{self, CategoryView},
};

use super::{ml::Cache, replica::Replica};

pub struct Selection {
    category: &'static Category,
    matched: HashSet<i64>,
    unresolved: HashSet<i64>,
}

impl Selection {
    pub fn new(
        cache: &Cache,
        category: &'static Category,
        candidates: &HashSet<i64>,
    ) -> Result<Self> {
        Ok(Self {
            category,
            matched: cache
                .matches(&[category.query()])?
                .into_iter()
                .flatten()
                .collect(),
            unresolved: cache.pending()?.intersection(candidates).copied().collect(),
        })
    }

    pub fn may_include(&self, file_id: i64) -> bool {
        self.matched.contains(&file_id) || self.unresolved.contains(&file_id)
    }

    pub fn includes(&self, file: &File) -> bool {
        self.matched.contains(&file.id) && self.category.includes(file.kind)
    }

    pub fn missing(
        &self,
        replica: &Replica<'_>,
        album: Option<i64>,
        selected: impl Fn(&File) -> bool,
    ) -> Result<usize> {
        if self.unresolved.is_empty() {
            return Ok(0);
        }
        replica.files(album, None, None, |rows| {
            let mut missing = 0;
            for row in rows {
                let entry = row?;
                if !self.unresolved.contains(&entry.id) {
                    continue;
                }
                let needed = match &entry.file {
                    Ok(file) => selected(file) && self.category.includes(file.kind),
                    Err(_) => true,
                };
                missing += usize::from(needed);
            }
            Ok(missing)
        })
    }
}

pub fn list(
    cache: &Cache,
    replica: &Replica<'_>,
    album: Option<i64>,
    mut incomplete: bool,
    args: &ListArgs,
    as_json: bool,
) -> Result<()> {
    let queries: Vec<_> = CATEGORIES.iter().map(Category::query).collect();
    let matches = cache.matches(&queries)?;
    let relevant: HashSet<i64> = matches
        .iter()
        .flatten()
        .copied()
        .chain(cache.pending()?)
        .collect();
    let kinds = replica.files(album, None, None, |rows| {
        let mut kinds = HashMap::new();
        for row in rows {
            let entry = row?;
            if !relevant.contains(&entry.id) {
                continue;
            }
            match entry.file {
                Ok(file) => {
                    kinds.insert(file.id, file.kind);
                }
                Err(error) => {
                    eprintln!("file {}: {error:#}", entry.id);
                    incomplete = true;
                }
            }
        }
        Ok(kinds)
    })?;
    let mut categories: Vec<CategoryView> = CATEGORIES
        .iter()
        .zip(&matches)
        .filter_map(|(category, file_ids)| {
            let file_count = file_ids
                .iter()
                .filter(|id| kinds.get(id).is_some_and(|&kind| category.includes(kind)))
                .count();
            (file_count > 0).then(|| CategoryView::new(category.title, file_count))
        })
        .collect();
    categories.sort_by_key(|category| Reverse(category.file_count));
    output::categories(categories.into_iter(), args, as_json)?;
    ensure!(!incomplete, "Discover list is incomplete");
    Ok(())
}
