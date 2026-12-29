//! The playlist's rows for the list view: read page by page as they come into
//! view, so a playlist of 60,000 tracks costs what is on the screen.

use std::cell::{Cell, RefCell};
use std::collections::{BTreeMap, HashSet};

use fxmp_app::playlist::{PlaylistRow, RowState};
use slint::{Model, ModelNotify, ModelTracker};

use crate::texts;
use crate::TrackItem;

pub const PAGE: usize = 100;
/// Pages kept; the farthest from the one just read go first.
const KEPT: usize = 12;

#[derive(Default)]
pub struct PlaylistModel {
    count: Cell<usize>,
    pages: RefCell<BTreeMap<usize, Vec<TrackItem>>>,
    asked: RefCell<HashSet<usize>>,
    /// Pages the view wants, collected while it draws.
    wanted: RefCell<Vec<usize>>,
    notify: ModelNotify,
}

impl PlaylistModel {
    /// A changed playlist (or filter): every row is read again.
    pub fn reset(&self, count: usize) {
        self.pages.borrow_mut().clear();
        self.asked.borrow_mut().clear();
        self.wanted.borrow_mut().clear();
        self.count.set(count);
        self.notify.reset();
    }

    pub fn take_wanted(&self) -> Vec<usize> {
        self.wanted.take()
    }

    pub fn fill(&self, page: usize, rows: &[PlaylistRow]) {
        let items: Vec<TrackItem> = rows.iter().map(item).collect();
        let len = items.len();
        {
            let mut pages = self.pages.borrow_mut();
            pages.insert(page, items);
            while pages.len() > KEPT {
                let far = *pages
                    .keys()
                    .max_by_key(|p| p.abs_diff(page))
                    .expect("not empty");
                pages.remove(&far);
                self.asked.borrow_mut().remove(&far);
            }
        }
        for row in page * PAGE..(page * PAGE + len).min(self.count.get()) {
            self.notify.row_changed(row);
        }
    }
}

fn item(row: &PlaylistRow) -> TrackItem {
    TrackItem {
        ready: true,
        index: row.index as i32,
        id: row.id.to_string().into(),
        label: texts::track_label(&row.artist, &row.title, row.year).into(),
        time: row
            .duration_ms
            .map(|d| texts::format_time(d, false))
            .unwrap_or_default()
            .into(),
        played: row.state == RowState::Played,
        current: row.state == RowState::Current,
        manual: row.manual,
    }
}

impl Model for PlaylistModel {
    type Data = TrackItem;

    fn row_count(&self) -> usize {
        self.count.get()
    }

    fn row_data(&self, row: usize) -> Option<TrackItem> {
        if row >= self.count.get() {
            return None;
        }
        let page = row / PAGE;
        if let Some(items) = self.pages.borrow().get(&page) {
            return Some(items.get(row % PAGE).cloned().unwrap_or_default());
        }
        if self.asked.borrow_mut().insert(page) {
            self.wanted.borrow_mut().push(page);
            crate::view::later(|v| v.load_wanted_pages());
        }
        Some(TrackItem::default())
    }

    fn model_tracker(&self) -> &dyn ModelTracker {
        &self.notify
    }

    fn as_any(&self) -> &dyn std::any::Any {
        self
    }
}
