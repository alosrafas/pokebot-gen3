import shutil
import threading
import time
import tkinter.font
import webbrowser
from textwrap import dedent
from tkinter import Menu, Tk, Toplevel, ttk
from pathlib import Path
from typing import Callable, Union

from showinfm import show_in_file_manager

from modules.console import console
from modules.context import context
from modules.gui.debug_menu import DebugMenu
from modules.gui.multi_select_window import ask_for_confirmation
from modules.gui.scaling import scaled
from modules.libmgba import LibmgbaEmulator
from modules.memory import GameState, get_game_state
from modules.modes import get_bot_modes
from modules.operator_device import (
    OperatorDeviceError,
    download_save_from_operator,
    upload_save_to_operator,
)
from modules.version import pokebot_name, pokebot_version


class EmulatorControls:
    def __init__(self, window: Tk):
        self.window = window
        self.last_known_bot_mode = context.bot_mode

        self.frame: Union[ttk.Frame, None] = None
        self.menu_bar: Union[Menu, None] = None
        self.bot_mode_button: ttk.Button
        self.bot_mode_menu: tkinter.Menu | None
        self.speed_1x_button: ttk.Button
        self.speed_menu_button: ttk.Button | None
        self.unthrottled_button: ttk.Button
        self.toggle_video_button: ttk.Button
        self.toggle_audio_button: ttk.Button
        self.bot_message: ttk.Label
        self.stats_label: ttk.Label

        self.emulator_menu: Menu | None = None
        self.profile_menu: Menu | None = None
        self.help_menu: Menu | None = None
        self.debug_menu: Menu | None = None
        self._upload_in_progress = False
        self._download_in_progress = False
        self._operator_dialog: Toplevel | None = None

    def get_additional_width(self) -> int:
        return 0

    def get_additional_height(self) -> int:
        return scaled(200)

    def add_to_window(self) -> None:
        from modules.gui import LoadStateWindow

        self.menu_bar = Menu(self.window)

        self.emulator_menu = Menu(self.window, tearoff=0)
        self.emulator_menu.add_command(label="Load Save State", command=lambda: LoadStateWindow(self.window))
        self.emulator_menu.add_command(
            label="New Save State", command=lambda: context.emulator.create_save_state("Manual")
        )
        self.emulator_menu.add_command(
            label="Take Screenshot", command=lambda: context.emulator.take_screenshot("manual")
        )
        self.emulator_menu.add_separator()
        self.emulator_menu.add_command(
            label="Download Save from Operator Cartridge", command=self._download_save_from_operator
        )
        self.emulator_menu.add_command(label="Upload Save to Operator Cartridge", command=self._upload_save_to_operator)
        self.emulator_menu.add_separator()
        self.emulator_menu.add_command(label="Reset", command=context.emulator.reset)

        self.profile_menu = Menu(self.window, tearoff=0)
        self.profile_menu.add_command(
            label="Open Profile Folder", command=lambda: show_in_file_manager(str(context.profile.path))
        )
        self.profile_menu.add_command(label="Reset Shiny Phase Stats", command=self._reset_shiny_phase_stats)

        self.help_menu = Menu(self.window, tearoff=0)
        self.help_menu.add_command(
            label=f"{pokebot_name} Wiki",
            command=lambda: webbrowser.open_new_tab("https://github.com/40Cakes/pokebot-gen3/tree/main/wiki"),
        )
        self.help_menu.add_command(
            label="Discord #pokebot-gen3-support",
            command=lambda: webbrowser.open_new_tab(
                "https://discord.com/channels/1057088810950860850/1139190426834833528"
            ),
        )

        self.menu_bar.add_cascade(label="Emulator", menu=self.emulator_menu)
        self.menu_bar.add_cascade(label="Profile", menu=self.profile_menu)
        self.menu_bar.add_cascade(label="Help", menu=self.help_menu)

        if context.debug:
            self.debug_menu = DebugMenu(self.window)
            self.menu_bar.add_cascade(label="Debug", menu=self.debug_menu)

        self.window.config(menu=self.menu_bar)

        self.frame = ttk.Frame(self.window, padding=5)
        self.frame.grid(row=1, sticky="NSWE")
        self.frame.columnconfigure(1, weight=1)
        self.frame.rowconfigure(1, weight=1)

        self._add_bot_mode_controls(row=0, column=0)
        self._add_speed_controls(row=0, column=1, sticky="N")
        self._add_settings_controls(row=0, column=2)

        self._add_message_area(row=1, column=0, columnspan=3)
        self._add_stats_and_version_notice(row=2, column=0, columnspan=3)

        self.update()

    def remove_from_window(self) -> None:
        if self._operator_dialog is not None:
            self._operator_dialog.destroy()
            self._operator_dialog = None
        if self.frame:
            self.frame.destroy()

        self.frame = None

    def update(self) -> None:
        if self.frame is None:
            return

        self.bot_mode_button.config(text=f"{context.bot_mode} ▾")
        self._set_button_colour(self.bot_mode_button, active_condition=context.bot_mode == "Manual")

        if context.emulation_speed > 1:
            speed_text = f"{context.emulation_speed}× ▾"
        else:
            speed_text = "… ▾"
        self.speed_menu_button.config(text=speed_text)

        self._set_button_colour(self.speed_1x_button, active_condition=context.emulation_speed == 1)
        self._set_button_colour(self.speed_menu_button, active_condition=context.emulation_speed > 1)
        self._set_button_colour(self.unthrottled_button, active_condition=context.emulation_speed == 0)

        self._set_button_colour(self.toggle_video_button, active_condition=context.video)
        self._set_button_colour(
            self.toggle_audio_button, active_condition=context.audio, disabled_condition=context.emulation_speed == 0
        )

        self.bot_message.config(text=context.message)

    def on_frame_render(self):
        self._update_stats()
        if context.bot_mode != self.last_known_bot_mode:
            self.last_known_bot_mode = context.bot_mode
            self.update()

    def on_video_output_click(self, click_location: tuple[int, int], scale: int):
        pass

    def _add_bot_mode_controls(self, row: int, column: int):
        group = ttk.Frame(self.frame)
        group.grid(row=row, column=column, sticky="W")

        def select_bot_mode(mode: str):
            if mode == "Manual":
                context.set_manual_mode(enable_video_and_slow_down=False)
            else:
                context.bot_mode = mode
            if self.bot_mode_menu:
                self.bot_mode_menu.destroy()
                self.bot_mode_menu = None

        def open_bot_mode_menu():
            bold_font = tkinter.font.Font(self.window, weight="bold", size=10)

            self.bot_mode_menu = tkinter.Menu(self.window, tearoff=0)
            if context.bot_mode == "Manual":
                self.bot_mode_menu.add_command(label="Manual", font=bold_font)
            else:
                self.bot_mode_menu.add_command(label="Manual", command=lambda: select_bot_mode("Manual"))
            self.bot_mode_menu.add_separator()
            disabled_modes = []
            for mode in get_bot_modes():
                if mode.name() == context.bot_mode:
                    self.bot_mode_menu.add_command(label=mode.name(), font=bold_font)
                    continue

                if get_game_state() not in (GameState.TITLE_SCREEN, GameState.MAIN_MENU):
                    try:
                        is_selectable = mode.is_selectable()
                    except Exception:
                        if context.debug:
                            console.print_exception()
                        is_selectable = False
                else:
                    is_selectable = False

                if is_selectable:
                    self.bot_mode_menu.add_command(label=mode.name(), command=lambda m=mode: select_bot_mode(m.name()))
                else:
                    disabled_modes.append(mode.name())
            if disabled_modes:
                if len(disabled_modes) < len(get_bot_modes()):
                    self.bot_mode_menu.add_separator()
                for mode_name in disabled_modes:
                    self.bot_mode_menu.add_command(label=mode_name, state="disabled")
            self.bot_mode_menu.tk_popup(
                self.bot_mode_button.winfo_rootx(),
                self.bot_mode_button.winfo_rooty() + self.bot_mode_button.winfo_height(),
            )

        ttk.Label(group, text="Bot Mode:", justify="left").grid(row=0, sticky="W")
        self.bot_mode_button = ttk.Button(
            group, text=f"{context.bot_mode} ▾", width=20, padding=(0, 3), cursor="hand2", command=open_bot_mode_menu
        )
        self.bot_mode_button.grid(row=1, sticky="W", padx=0)

    def _add_speed_controls(self, row: int, column: int, sticky: str = "W"):
        def set_emulation_speed(speed: int) -> None:
            context.emulation_speed = speed
            self.update()

        def open_speed_menu():
            bold_font = tkinter.font.Font(self.window, weight="bold", size=10)
            self.speed_menu = tkinter.Menu(self.window, tearoff=0)

            speeds = [
                (f"1× (key: {context.config.keys.emulator.set_speed_1x})", 1),
                (f"2× (key: {context.config.keys.emulator.set_speed_2x})", 2),
                (f"3× (key: {context.config.keys.emulator.set_speed_3x})", 3),
                (f"4× (key: {context.config.keys.emulator.set_speed_4x})", 4),
                (f"8× (key: {context.config.keys.emulator.set_speed_8x})", 8),
                (f"16× (key: {context.config.keys.emulator.set_speed_16x})", 16),
                (f"32× (key: {context.config.keys.emulator.set_speed_32x})", 32),
                (f"Unthrottled (key: {context.config.keys.emulator.set_speed_unthrottled})", 0),
            ]
            for label, speed in speeds:
                if context.emulation_speed == speed:
                    self.speed_menu.add_command(
                        label=label, font=bold_font, command=lambda s=speed: set_emulation_speed(s)
                    )
                else:
                    self.speed_menu.add_command(label=label, command=lambda s=speed: set_emulation_speed(s))

            self.speed_menu.tk_popup(
                self.speed_menu_button.winfo_rootx(),
                self.speed_menu_button.winfo_rooty() + self.speed_menu_button.winfo_height(),
            )

        group = ttk.Frame(self.frame)
        group.grid(row=row, column=column, sticky=sticky)
        group.columnconfigure(3, weight=1)

        ttk.Label(group, text="Emulation Speed:", justify="left").grid(row=0, column=0, columnspan=4, sticky="W")

        button_settings = {"width": 4, "padding": (0, 3), "cursor": "hand2"}
        menu_button_settings = {**button_settings, "width": 6}
        self.speed_1x_button = ttk.Button(group, text="1×", **button_settings, command=lambda: set_emulation_speed(1))
        self.speed_menu_button = ttk.Button(group, text="…", **menu_button_settings, command=open_speed_menu)
        self.unthrottled_button = ttk.Button(group, text="∞", **button_settings, command=lambda: set_emulation_speed(0))

        self.speed_1x_button.grid(row=1, column=0)
        self.speed_menu_button.grid(row=1, column=1)
        self.unthrottled_button.grid(row=1, column=2)

    def _add_settings_controls(self, row: int, column: int):
        group = ttk.Frame(self.frame)
        style = ttk.Style()
        style.map(
            "Accent.TButton",
            foreground=[("!active", "white"), ("active", "white"), ("pressed", "white")],
            background=[("!active", "purple1"), ("active", "purple3"), ("pressed", "purple1")],
        )
        group.grid(row=row, column=column, sticky="W")

        ttk.Label(group, text="Other Settings:").grid(row=0, columnspan=2, sticky="W")

        button_settings = {"width": 6, "padding": (0, 3), "cursor": "hand2"}
        self.toggle_video_button = ttk.Button(group, text="Video", **button_settings, command=context.toggle_video)
        self.toggle_audio_button = ttk.Button(group, text="Audio", **button_settings, command=context.toggle_audio)

        self.toggle_video_button.grid(row=1, column=0, padx=2)
        self.toggle_audio_button.grid(row=1, column=1, padx=2)

    def _add_message_area(self, row: int, column: int, columnspan: int = 1):
        group = ttk.LabelFrame(self.frame, text="Message:", padding=(10, 5))
        group.grid(row=row, column=column, columnspan=columnspan, sticky="NSWE", pady=10)

        self.bot_message = ttk.Label(group, wraplength=440, justify="left")
        self.bot_message.grid(row=0, sticky="NW")

    def _add_stats_and_version_notice(self, row: int, column: int, columnspan: int = 1):
        group = ttk.Frame(self.frame)
        group.columnconfigure(0, weight=1)
        group.grid(row=row, column=column, columnspan=columnspan, sticky="SWE")

        self.stats_label = ttk.Label(group, text="", foreground="grey", font=tkinter.font.Font(size=9))
        self.stats_label.grid(row=0, column=0, sticky="W")

        version_label = ttk.Label(
            group,
            text=f"{context.rom.short_game_name} - {pokebot_name} {pokebot_version}",
            foreground="grey" if not context.rom.game_name.startswith("Unsupported") else "red",
            font=tkinter.font.Font(size=9),
        )

        # In debug mode, we are displaying more performance stats in the footer (left side.)
        # So for game with particularly long names (e.g. 'LeafGreen (E) (Rev 1)', the stats
        # and the game/version info on the right combined become wider than the emulator screen,
        # leading to the window growing and shrinking.
        #
        # This puts the game/version info in a separate line in debug mode.
        if context.debug:
            version_label.grid(row=1, column=0, sticky="W")
        else:
            version_label.grid(row=0, column=1, sticky="E")

    def _set_button_colour(self, button: ttk.Button, active_condition: bool, disabled_condition: bool = False) -> None:
        if disabled_condition:
            button.config(style="TButton", state="disabled")
        elif active_condition:
            button.config(style="Accent.TButton", state="normal")
        else:
            button.config(style="TButton", state="normal")

    def _update_stats(self):
        stats = []
        current_fps = context.emulator.get_current_fps()
        current_load = context.emulator.get_current_time_spent_in_bot_fraction()
        if current_fps:
            stats.append(f"{current_fps:,}fps ({current_fps / 59.727500569606:0.2f}x)")
        if context.profile:
            stats.append(f"{context.stats.encounter_rate:,}/h")
        if context.debug:
            stats.append(f"{round(current_load * 100, 1)}%")
        self.stats_label.config(text=" | ".join(stats))

    def _reset_shiny_phase_stats(self):
        is_the_user_sure = ask_for_confirmation(dedent("""
                This will reset all stats from your current shiny phase -- such
                as encounters, IV/SV records, fishing attempts etc. -- to zero.
                
                That can be useful if for example you have changed location and
                would like to start hunting on this route with a clean slate
                instead of having some random encounters from the way to get
                here show up.
                
                Total encounter numbers will not be affected.
                
                This cannot be undone! Are you sure you want to proceed?
                """))

        if is_the_user_sure:
            context.stats.clear_current_shiny_phase()
            context.message = "Shiny phase stats have been reset to zero."

    def _show_operator_confirmation(self, title: str, message: str, on_confirm: Callable[[], None]) -> None:
        if self._operator_dialog is not None:
            self._operator_dialog.lift()
            return

        # This dialog is intentionally non-blocking. The emulator loop drives Tk via
        # window.update(), so a nested blocking event loop (like ask_for_confirmation uses)
        # would freeze the window before its buttons can respond.
        dialog = Toplevel(self.window)
        self._operator_dialog = dialog
        dialog.title(title)
        dialog.transient(self.window)
        dialog_closed = [False]

        def close_dialog(*_args) -> None:
            if dialog_closed[0]:
                return
            dialog_closed[0] = True
            if self._operator_dialog is dialog:
                self._operator_dialog = None
            dialog.destroy()

        def confirm() -> None:
            close_dialog()
            on_confirm()

        dialog.protocol("WM_DELETE_WINDOW", close_dialog)
        dialog.bind("<Escape>", close_dialog)
        dialog.rowconfigure(0, weight=1)
        dialog.columnconfigure(0, weight=1)

        frame = ttk.Frame(dialog, padding=10)
        frame.pack(fill="both", expand=True)
        label = ttk.Label(
            frame,
            text=message,
            anchor="center",
            justify="center",
            wraplength=scaled(320),
        )
        label.pack(pady=15)

        button_frame = ttk.Frame(frame)
        button_frame.pack(pady=(0, 10))
        yes_button = ttk.Button(button_frame, text="Yes", command=confirm, cursor="hand2")
        yes_button.grid(row=0, column=0, padx=10)
        no_button = ttk.Button(button_frame, text="No", command=close_dialog, cursor="hand2")
        no_button.grid(row=0, column=1, padx=10)

        # Let Tk compute the space needed for the wrapped text and the buttons, rather than
        # guessing a fixed height that can clip the buttons at larger UI scales.
        dialog.update_idletasks()
        dialog_width = max(dialog.winfo_reqwidth(), scaled(420))
        dialog_height = dialog.winfo_reqheight()
        dialog.geometry(f"{dialog_width}x{dialog_height}")
        dialog.minsize(dialog_width, dialog_height)

        dialog.lift()
        dialog.focus_force()
        yes_button.focus_set()

    def _transfer_in_progress(self) -> bool:
        if self._upload_in_progress or self._download_in_progress:
            context.message = "An Operator save transfer is already in progress..."
            self.update()
            return True
        return False

    def _upload_save_to_operator(self):
        if context.emulator is None or self._transfer_in_progress():
            return
        self._show_operator_confirmation(
            "Upload Save to Operator",
            dedent("""\
                    This will upload the emulator's current save file to the game
                    cartridge in the Operator, overwriting the save that is currently
                    on the cartridge.

                    Please make sure you have saved your progress in-game first.
                    Are you sure you want to proceed?
                    """),
            self._start_upload_save_to_operator,
        )

    def _download_save_from_operator(self):
        if context.emulator is None or self._transfer_in_progress():
            return
        self._show_operator_confirmation(
            "Download Save from Operator",
            dedent("""\
                    This will download the save file from the game cartridge in the
                    Operator, replace the emulator's current save with it, and
                    restart the emulator.

                    Any unsaved progress in the current emulator session will be lost.
                    Are you sure you want to proceed?
                    """),
            self._start_download_save_from_operator,
        )

    def _start_download_save_from_operator(self):
        self._download_in_progress = True
        context.message = "Downloading save from the Operator cartridge..."
        self.update()
        self.window.update_idletasks()

        def run_download() -> None:
            try:
                save_data = download_save_from_operator()
            except OperatorDeviceError as error:
                self._download_in_progress = False
                context.message = f"Download from Operator failed: {error}"
                console.print(f"[bold red]Download from Operator failed:[/] {error}")
                return
            except Exception as error:
                self._download_in_progress = False
                context.message = f"Download from Operator failed: {error}"
                console.print_exception()
                return

            from modules.main import submit_to_work_queue

            submit_to_work_queue(lambda: self._apply_downloaded_save(save_data))

        threading.Thread(target=run_download, name="operator-save-download", daemon=True).start()

    def _apply_downloaded_save(self, save_data: bytes) -> None:
        try:
            if context.emulator is None or context.profile is None:
                self._download_in_progress = False
                return

            profile = context.profile
            save_path = profile.path / "current_save.sav"
            state_path = profile.path / "current_state.ss1"
            saves_directory = profile.path / "saves"
            states_directory = profile.path / "states"
            saves_directory.mkdir(exist_ok=True)
            states_directory.mkdir(exist_ok=True)
            timestamp = time.strftime("%Y-%m-%d_%H-%M-%S")

            old_save = save_path.read_bytes() if save_path.exists() else None
            if old_save is not None:
                (saves_directory / f"{timestamp}_before_operator_download.sav").write_bytes(old_save)
            old_state_backup: Path | None = None
            if state_path.exists():
                old_state_backup = states_directory / f"{timestamp}_before_operator_download.ss1"
                shutil.copyfile(state_path, old_state_backup)

            old_emulator = context.emulator
            old_emulator.shutdown(save_state=False)
            save_path.write_bytes(save_data)
            if state_path.exists():
                state_path.unlink()

            try:
                new_emulator = LibmgbaEmulator(profile, context.gui.on_frame)
            except Exception:
                # Put the previous save/state back so the bot remains usable.
                if old_save is None:
                    save_path.unlink(missing_ok=True)
                else:
                    save_path.write_bytes(old_save)
                if old_state_backup is not None and old_state_backup.exists():
                    shutil.copyfile(old_state_backup, state_path)
                raise

            context.emulator = new_emulator
            context.frame = 0
            context.set_manual_mode()
        except Exception as error:
            self._download_in_progress = False
            context.message = f"Failed to load the downloaded save: {error}"
            console.print_exception()
            return

        self._download_in_progress = False
        context.message = f"Downloaded save from the Operator cartridge ({len(save_data):,} B) and restarted emulator."
        console.print(f"[green]{context.message}[/]")

    def _start_upload_save_to_operator(self):
        if context.emulator is None:
            return
        try:
            save_data = context.emulator.read_save_data()
        except Exception as error:
            context.message = f"Could not read the emulator's save data: {error}"
            console.print_exception()
            self.update()
            return

        self._upload_in_progress = True
        context.message = "Uploading save to the Operator cartridge..."
        self.update()
        self.window.update_idletasks()

        last_reported = [-1]

        def report_progress(percent: int) -> None:
            if percent == 100 or percent - last_reported[0] >= 5:
                last_reported[0] = percent
                context.message = f"Uploading save to the Operator cartridge... {percent}%"

        def run_upload() -> None:
            try:
                upload_save_to_operator(save_data, progress_callback=report_progress)
            except OperatorDeviceError as error:
                self._upload_in_progress = False
                context.message = f"Upload to Operator failed: {error}"
                console.print(f"[bold red]Upload to Operator failed:[/] {error}")
                return
            except Exception as error:
                self._upload_in_progress = False
                context.message = f"Upload to Operator failed: {error}"
                console.print_exception()
                return

            self._upload_in_progress = False
            context.message = f"Save uploaded to the Operator cartridge ({len(save_data):,} B) and verified."
            console.print(f"[green]{context.message}[/]")

        threading.Thread(target=run_upload, name="operator-save-upload", daemon=True).start()


class DebugTab:
    def draw(self, root: ttk.Notebook):
        pass

    def update(self, emulator: "LibmgbaEmulator"):
        pass

    def on_video_output_click(self, click_location: tuple[int, int], scale: int):
        pass


class DebugEmulatorControls(EmulatorControls):
    def __init__(self, window: Tk):
        super().__init__(window)
        self.debug_notebook = None
        self.debug_frame: Union[ttk.Frame, None] = None
        self.debug_notebook: ttk.Notebook
        self.debug_tabs: list[DebugTab] = []

    def get_additional_width(self) -> int:
        return scaled(550)

    def add_to_window(self):
        self.debug_frame = ttk.Frame(self.window, padding=(10, 5))
        self.debug_frame.rowconfigure(0, weight=1)
        self.debug_frame.columnconfigure(0, weight=1)
        self.debug_frame.grid(row=0, column=1, rowspan=2, sticky="NWES")

        self.debug_notebook = ttk.Notebook(self.debug_frame)
        for tab in self.debug_tabs:
            tab.draw(self.debug_notebook)
        self.debug_notebook.grid(sticky="NWES")
        self.debug_notebook.bind("<<NotebookTabChanged>>", self.on_tab_change)

        super().add_to_window()

    def add_tab(self, tab: DebugTab):
        self.debug_tabs.append(tab)
        if self.debug_frame is not None:
            tab.draw(self.debug_notebook)

    def on_frame_render(self):
        super().on_frame_render()
        index = self.debug_notebook.index("current")
        self.debug_tabs[index].update(context.emulator)

    def on_video_output_click(self, click_location: tuple[int, int], scale: int):
        super().on_video_output_click(click_location, scale)
        index = self.debug_notebook.index("current")
        self.debug_tabs[index].on_video_output_click(click_location, scale)

    def on_tab_change(self, event):
        index = self.debug_notebook.index("current")
        self.debug_tabs[index].update(context.emulator)

    def remove_from_window(self):
        super().remove_from_window()

        if self.debug_frame:
            self.debug_frame.destroy()
        self.debug_frame = None
