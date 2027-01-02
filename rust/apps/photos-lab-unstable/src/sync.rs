use ente_collections::{Error as CollectionError, client};

use crate::{Result, catalog::Catalog};

impl Catalog {
    fn session(&self) -> Result<&ente_core::Session> {
        Ok(self.login.while_active(|| &self.login.session)?)
    }

    pub(super) async fn sync(&mut self) -> Result<()> {
        let (mut since, mut trash_cursor) = self.cursors()?;
        let page = client::diff(self.session()?, since).await?;
        if !page.collections.is_empty() {
            since = page.cursor;
            self.apply_collections(page)?;
        }

        while let Some((id, cursor)) = self.next_collection()? {
            match client::files_diff(self.session()?, id, cursor).await {
                Ok(page) => self.apply_files(id, page)?,
                Err(CollectionError::Http(error)) if error.status_code() == Some(404) => {
                    let changes = client::diff(self.session()?, since).await?;
                    if !changes
                        .collections
                        .iter()
                        .any(|c| c.id == id && c.is_deleted())
                    {
                        return Err(CollectionError::Http(error).into());
                    }
                    since = changes.cursor;
                    self.apply_collections(changes)?;
                }
                Err(error) => return Err(error.into()),
            }
        }

        loop {
            let page = client::trash_diff(self.session()?, trash_cursor).await?;
            let has_more = page.has_more;
            trash_cursor = page.cursor;
            if !page.entries.is_empty() {
                self.apply_trash(page)?;
            }
            if !has_more {
                break;
            }
        }
        Ok(())
    }
}
