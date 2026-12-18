use crate::{config::config_path, theme, updater::is_newer_version};
use eframe::egui::{self, Align, Color32, Layout, RichText, Stroke};
use std::fs;

const VERSION: &str = env!("CARGO_PKG_VERSION");
const NOTES: &str = include_str!(concat!("../releases/", env!("CARGO_PKG_VERSION"), ".md"));

pub fn pending(first_run: bool) -> bool {
    if first_run {
        let _ = acknowledge();
        return false;
    }
    // Older versions never recorded a dismissal. A pre-existing profile is an upgrade.
    config_path()
        .ok()
        .and_then(|p| fs::read_to_string(p.with_file_name("last-seen-version")).ok())
        .is_none_or(|last| is_newer_version(VERSION, last.trim()).unwrap_or(true))
}

pub fn acknowledge() -> Result<(), String> {
    let path = config_path()?.with_file_name("last-seen-version");
    fs::create_dir_all(path.parent().unwrap())
        .and_then(|()| fs::write(&path, VERSION))
        .map_err(|error| format!("Could not save release note preference. {error}"))
}

pub fn show(ctx: &egui::Context) -> bool {
    let accent = Color32::from_rgb(145, 196, 241);
    let frame = egui::Frame::new()
        .fill(theme::SIDEBAR)
        .stroke(Stroke::new(1.0, theme::SURFACE_HOVER))
        .corner_radius(16)
        .inner_margin(24);
    egui::Modal::new("whats-new".into())
        .frame(frame)
        .backdrop_color(Color32::from_black_alpha(165))
        .show(ctx, |ui| {
            ui.set_width(464.0);
            ui.horizontal(|ui| {
                ui.label(
                    RichText::new("What’s New")
                        .size(25.0)
                        .strong()
                        .color(theme::TEXT),
                );
                ui.with_layout(Layout::right_to_left(Align::Center), |ui| {
                    egui::Frame::new()
                        .fill(theme::ACCENT.gamma_multiply(0.32))
                        .inner_margin(6)
                        .corner_radius(6)
                        .show(ui, |ui| {
                            ui.label(
                                RichText::new(format!("ShellHopper  {VERSION}"))
                                    .size(12.0)
                                    .color(accent),
                            );
                        });
                });
            });
            ui.add_space(12.0);
            ui.separator();
            egui::ScrollArea::vertical()
                .max_height((ctx.content_rect().height() - 200.0).max(160.0))
                .auto_shrink([false, true])
                .show(ui, |ui| {
                    for section in NOTES.trim().split("\n\n") {
                        let (title, text) = section
                            .trim_start_matches("### ")
                            .split_once('\n')
                            .unwrap_or((section, ""));
                        ui.add_space(12.0);
                        ui.label(RichText::new(title).strong().size(15.0).color(accent));
                        ui.add_space(2.0);
                        ui.label(RichText::new(text).size(13.5).color(theme::TEXT));
                    }
                });
            ui.add_space(15.0);
            ui.separator();
            ui.add_space(9.0);
            ui.with_layout(Layout::right_to_left(Align::Center), |ui| {
                ui.add(theme::primary_button("OK", 92.0)).clicked()
            })
            .inner
        })
        .inner
}
