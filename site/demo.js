(() => {
  function pressed(buttons, selected) {
    buttons.forEach((button) => {
      button.setAttribute("aria-pressed", String(button === selected));
    });
  }

  function swipes(surface, choices, selectedIndex, select) {
    let start;
    surface.addEventListener("pointerdown", (event) => {
      if (!event.isPrimary || event.pointerType !== "touch" ||
          event.target.closest("button, a, input, textarea, label")) return;
      start = { id: event.pointerId, x: event.clientX, y: event.clientY };
      surface.setPointerCapture(event.pointerId);
    });
    surface.addEventListener("pointercancel", () => { start = undefined; });
    surface.addEventListener("pointerup", (event) => {
      if (start?.id !== event.pointerId) return;
      const x = event.clientX - start.x;
      const y = event.clientY - start.y;
      start = undefined;
      if (Math.abs(x) < 55 || Math.abs(x) <= Math.abs(y) * 1.4) return;
      const next = (selectedIndex() + (x < 0 ? 1 : -1) + choices.length) % choices.length;
      select(choices[next]);
    });
  }

  const chat = document.querySelector(".chat-demo");
  const sceneButtons = [...chat.querySelectorAll("[data-scene-button]")];
  const scenes = [...chat.querySelectorAll("[data-scene]")];
  const reducedMotion = matchMedia("(prefers-reduced-motion: reduce)");

  const gif = chat.querySelector("[data-gif]");
  const trail = chat.querySelector(".trail-gif img");
  const still = trail.getAttribute("src");
  function showGif(playing) {
    trail.src = playing ? trail.dataset.animated : still;
    gif.textContent = playing ? gif.dataset.playing : gif.dataset.idle;
    gif.setAttribute("aria-pressed", String(playing));
  }
  showGif(false);
  gif.addEventListener("click", () => showGif(gif.getAttribute("aria-pressed") !== "true"));
  reducedMotion.addEventListener("change", (event) => {
    if (event.matches) showGif(false);
  });

  const playback = chat.querySelector("[data-play]");
  const progress = chat.querySelector("progress");
  let playbackTimer;
  function stopPlayback() {
    clearInterval(playbackTimer);
    playbackTimer = undefined;
    playback.textContent = playback.dataset.idle;
  }
  playback.addEventListener("click", () => {
    if (playbackTimer !== undefined) {
      stopPlayback();
      return;
    }
    const start = performance.now();
    progress.value = 0;
    playback.textContent = playback.dataset.playing;
    playbackTimer = setInterval(() => {
      progress.value = (performance.now() - start) / 1000;
      if (progress.value >= progress.max) stopPlayback();
    }, 100);
  });

  function selectScene(button) {
    pressed(sceneButtons, button);
    const active = button.dataset.sceneButton;
    scenes.forEach((scene) => { scene.hidden = scene.dataset.scene !== active; });
    if (active !== "voice") stopPlayback();
    if (active !== "gif") showGif(false);
  }
  sceneButtons.forEach((button) => button.addEventListener("click", () => selectScene(button)));
  const voiceTab = chat.querySelector("[data-scene-button=voice]");
  function openVoiceFromHash() {
    if (location.hash !== "#voice") return;
    selectScene(voiceTab);
    chat.scrollIntoView({ block: "start", behavior: "instant" });
  }
  window.addEventListener("hashchange", openVoiceFromHash);
  document.querySelectorAll('a[href="#voice"]').forEach((link) => {
    link.addEventListener("click", openVoiceFromHash);
  });
  if (location.hash === "#voice") {
    openVoiceFromHash();
    // Font metrics can move the chat after the initial fragment navigation.
    const realignment = new AbortController();
    for (const event of ["pointerdown", "wheel", "keydown"]) {
      window.addEventListener(event, () => realignment.abort(), {
        passive: true,
        signal: realignment.signal,
      });
    }
    document.fonts.ready.then(() => requestAnimationFrame(() => {
      if (!realignment.signal.aborted) openVoiceFromHash();
      realignment.abort();
    }));
  }

  const activeSceneIndex = () => sceneButtons.findIndex((button) => button.getAttribute("aria-pressed") === "true");
  swipes(chat.querySelector(".chat-body"), sceneButtons, activeSceneIndex, selectScene);

  const gallery = document.querySelector(".showcase");
  const screens = [...gallery.querySelectorAll("input[name=preview]")];
  if (matchMedia("(max-width: 620px)").matches) screens[1].checked = true;
  swipes(gallery.querySelector(".preview-images"), screens,
    () => screens.findIndex((radio) => radio.checked),
    (radio) => { radio.checked = true; });

  const form = chat.querySelector("[data-message-form]");
  const formLabel = form.querySelector("label");
  const draft = form.querySelector("input");
  const message = chat.querySelector("[data-message]");
  const edit = chat.querySelector("[data-edit]");
  const reply = chat.querySelector("[data-reply]");
  let editing = false;

  function closeForm() {
    form.hidden = true;
    edit.setAttribute("aria-expanded", "false");
    reply.setAttribute("aria-expanded", "false");
  }

  function openForm(button, editMode) {
    const alreadyOpen = !form.hidden && editing === editMode;
    closeForm();
    if (alreadyOpen) return;

    editing = editMode;
    formLabel.textContent = editing ? formLabel.dataset.editLabel : formLabel.dataset.replyLabel;
    draft.value = editing ? message.textContent : "";
    button.setAttribute("aria-expanded", "true");
    form.hidden = false;
    draft.focus();
  }

  edit.addEventListener("click", () => openForm(edit, true));
  reply.addEventListener("click", () => openForm(reply, false));
  form.addEventListener("submit", (event) => {
    event.preventDefault();
    const text = draft.value.trim();
    if (!text) {
      draft.value = "";
      draft.reportValidity();
      return;
    }
    if (editing) {
      message.textContent = text;
      chat.querySelector("[data-edited]").hidden = false;
    } else {
      chat.querySelector("[data-reply-text]").textContent = text;
      chat.querySelector("[data-reply-row]").hidden = false;
    }
    closeForm();
    (editing ? edit : reply).focus();
  });
  form.addEventListener("keydown", (event) => {
    if (event.key !== "Escape") return;
    closeForm();
    (editing ? edit : reply).focus();
  });

  const reaction = chat.querySelector("[data-reaction]");
  reaction.addEventListener("click", () => {
    const active = reaction.getAttribute("aria-pressed") !== "true";
    reaction.setAttribute("aria-pressed", String(active));
    reaction.querySelector("span").textContent = active ? "3" : "2";
  });

  const options = [...chat.querySelectorAll("[data-votes]")];
  const pollTotal = chat.querySelector("[data-poll-total]");
  const baseVotes = options.reduce((total, option) => total + Number(option.dataset.votes), 0);
  const totalLabel = pollTotal.textContent.trim().slice(String(baseVotes).length);
  function showPoll(selected) {
    pressed(options, selected);
    const total = baseVotes + Number(Boolean(selected));
    options.forEach((option) => {
      const percent = Math.round((Number(option.dataset.votes) + Number(option === selected)) / total * 100);
      option.style.setProperty("--result", percent + "%");
      option.querySelector("small").textContent = percent + "%";
    });
    pollTotal.textContent = total + totalLabel;
  }
  showPoll(null);
  options.forEach((option) => option.addEventListener("click", () => {
    showPoll(option.getAttribute("aria-pressed") === "true" ? null : option);
  }));

  const sent = chat.querySelector("[data-sticker-row]");
  chat.querySelectorAll("[data-sticker]").forEach((button) => {
    button.addEventListener("click", () => {
      const sticker = button.querySelector("img");
      sent.querySelector("img").replaceWith(sticker.cloneNode());
      sent.querySelector("img").className = "chat-sticker";
      sent.hidden = false;
    });
  });

  for (const setting of ["theme", "accent"]) {
    const attribute = "data-" + setting + "-choice";
    const choices = [...chat.querySelectorAll("[" + attribute + "]")];
    choices.forEach((choice) => choice.addEventListener("click", () => {
      chat.dataset[setting] = choice.getAttribute(attribute);
      pressed(choices, choice);
    }));
  }
  const wallpaper = chat.querySelector("[data-wallpaper]");
  wallpaper.addEventListener("click", () => {
    wallpaper.setAttribute("aria-pressed", String(chat.classList.toggle("mountains")));
  });

  function revealWords(text, write, complete) {
    if (reducedMotion.matches) {
      write(text);
      complete();
      return;
    }
    const words = text.split(" ");
    let index = 0;
    const timer = setInterval(() => {
      write(words.slice(0, ++index).join(" "));
      if (index === words.length) {
        clearInterval(timer);
        complete();
      }
    }, 100);
    return timer;
  }

  const transcribe = chat.querySelector("[data-transcribe]");
  const transcriptPanel = document.getElementById("voice-transcript");
  const transcript = chat.querySelector("[data-transcript]");
  const transcriptStatus = chat.querySelector("[data-transcript-status]");
  const copy = chat.querySelector("[data-copy]");
  const copyStatus = chat.querySelector("[data-copy-status]");
  let transcriptStarted = false;

  transcribe.addEventListener("click", () => {
    const expanded = transcriptPanel.hidden;
    transcriptPanel.hidden = !expanded;
    transcribe.setAttribute("aria-expanded", String(expanded));
    const label = expanded ? transcribe.dataset.closeLabel : transcribe.dataset.openLabel;
    transcribe.setAttribute("aria-label", label);
    transcribe.title = label;
    transcribe.querySelector("[data-collapse-icon]").toggleAttribute("hidden", !expanded);
    transcribe.querySelector("[data-transcribe-icon]").hidden = expanded;
    copyStatus.textContent = "";
    if (!expanded || transcriptStarted) return;

    transcriptStarted = true;
    revealWords(transcript.dataset.sample, (text) => { transcript.textContent = text; }, () => {
      copy.hidden = false;
      if (!transcriptPanel.hidden) transcriptStatus.textContent = transcript.textContent;
    });
  });

  copy.addEventListener("click", async () => {
    try {
      await navigator.clipboard.writeText(transcript.textContent);
      copyStatus.textContent = copyStatus.dataset.copied;
    } catch {
      const selection = window.getSelection();
      const range = document.createRange();
      range.selectNodeContents(transcript);
      selection.removeAllRanges();
      selection.addRange(range);
      copyStatus.textContent = copyStatus.dataset.select;
    }
  });

  const dictate = chat.querySelector("[data-dictate]");
  const replyInput = document.getElementById("voice-reply");
  const dictationStatus = chat.querySelector("[data-dictation-status]");
  let dictationTimer;

  function stopDictation() {
    clearInterval(dictationTimer);
    dictate.removeAttribute("aria-disabled");
  }

  replyInput.addEventListener("input", stopDictation);
  dictate.addEventListener("click", () => {
    if (dictate.getAttribute("aria-disabled") === "true") return;
    const prefix = replyInput.value.trimEnd();
    const sample = replyInput.dataset.dictation;
    if (prefix.endsWith(sample)) {
      replyInput.focus();
      return;
    }
    const separator = prefix ? " " : "";
    const text = sample.slice(0, Math.max(0, replyInput.maxLength - prefix.length - separator.length));
    if (!text) {
      replyInput.focus();
      return;
    }
    dictationStatus.textContent = "";
    dictate.setAttribute("aria-disabled", "true");
    dictationTimer = revealWords(text, (partial) => {
      replyInput.value = prefix + separator + partial;
    }, () => {
      stopDictation();
      dictationStatus.textContent = replyInput.value;
      if (document.activeElement === dictate) replyInput.focus();
    });
  });
})();
