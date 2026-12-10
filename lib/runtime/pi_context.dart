import 'dart:io';

import 'package:flutter/foundation.dart';

import '../memory/memory_store.dart';
import '../skills/skill_store.dart';
import 'runtime_layout.dart';

/// Writes the app-owned memory and skills into the guest, where Pi reads them.
///
/// Pi reads AGENTS.md and the skill list once per process, so a change only
/// reaches the model after the harness restarts. Everything here is regenerated
/// on every harness build; the app's JSON stays the source of truth.
class PiContextWriter {
  PiContextWriter(this.layout);

  final RuntimeLayout layout;

  static const _memoryMarker = '<!-- pocket-assistant-memory -->';

  Directory get _agentDir => Directory('${layout.rootfs}/root/.pi/agent');
  File get _memoryFile => File('${_agentDir.path}/AGENTS.md');
  Directory get _skillsDir => Directory('${_agentDir.path}/skills/pocket');
  File get _extensionFile => File('${_agentDir.path}/extensions/pocket-memory.ts');

  void write({required MemoryStore memory, required SkillStore skills}) {
    try {
      _agentDir.createSync(recursive: true);
      _writeMemory(memory);
      _writeSkills(skills);
      _writeExtension(memory.rememberAcrossChats);
    } catch (e) {
      debugPrint('pi context: could not write: $e');
    }
  }

  void _writeMemory(MemoryStore memory) {
    final markdown = memory.rememberAcrossChats ? memory.promptMarkdown() : null;
    if (markdown == null) {
      // Only remove a file this app wrote; a user's own AGENTS.md is not ours.
      if (_memoryFile.existsSync() && _memoryFile.readAsStringSync().contains(_memoryMarker)) {
        _memoryFile.deleteSync();
      }
      return;
    }
    _memoryFile.writeAsStringSync('$_memoryMarker\n$markdown\n');
  }

  void _writeSkills(SkillStore skills) {
    // Clear only the app's own skills directory; other skills in the agent dir
    // are not ours to delete.
    if (_skillsDir.existsSync()) _skillsDir.deleteSync(recursive: true);
    _skillsDir.createSync(recursive: true);
    for (final skill in skills.enabledSkills) {
      final dir = Directory('${_skillsDir.path}/${skill.id}');
      dir.createSync(recursive: true);
      File('${dir.path}/SKILL.md').writeAsStringSync(skill.markdown);
    }
  }

  void _writeExtension(bool enabled) {
    if (!enabled) {
      if (_extensionFile.existsSync()) _extensionFile.deleteSync();
      return;
    }
    _extensionFile.parent.createSync(recursive: true);
    _extensionFile.writeAsStringSync(memoryExtensionSource);
  }
}

/// A Pi extension that gives the agent one way to write a memory: append to a
/// file the app drains. It never rewrites the canonical store, so a bad line
/// costs one memory, not the list.
const memoryExtensionSource = r'''
import type { ExtensionAPI } from "@earendil-works/pi-coding-agent";
import { Type } from "typebox";
import { appendFileSync, existsSync, mkdirSync, readFileSync } from "node:fs";

const dir = "/workspace/.pocket";
const inbox = dir + "/memory-inbox.jsonl";
const memoryFile = "/root/.pi/agent/AGENTS.md";

function read(path: string): string {
  try {
    return existsSync(path) ? readFileSync(path, "utf8") : "";
  } catch {
    return "";
  }
}

export default function (pi: ExtensionAPI) {
  pi.registerTool({
    name: "remember",
    label: "Remember",
    description:
      "Save a durable fact or preference about the user for future conversations. Use only for stable facts, not for the current request.",
    promptGuidelines: [
      "Use remember when the user states a durable preference, fact, or project detail.",
      "Do not remember transient requests, guesses, or secrets."
    ],
    parameters: Type.Object({
      text: Type.String({ description: "One self-contained fact, in the user's terms." }),
      category: Type.Optional(
        Type.Union([Type.Literal("about"), Type.Literal("project")])
      )
    }),
    async execute(_toolCallId, params) {
      mkdirSync(dir, { recursive: true });
      appendFileSync(
        inbox,
        JSON.stringify({
          text: params.text,
          category: params.category ?? "about",
          at: new Date().toISOString()
        }) + "\n"
      );
      return {
        content: [{ type: "text", text: "Remembered: " + params.text }],
        details: {}
      };
    }
  });

  pi.registerTool({
    name: "recall",
    label: "Recall",
    description:
      "Read the facts you have remembered about the user, including facts saved earlier in this conversation.",
    promptGuidelines: [
      "Use recall when the user asks what you remember or when an earlier fact would change the answer."
    ],
    parameters: Type.Object({}),
    async execute() {
      const parts: string[] = [];
      const injected = read(memoryFile);
      if (injected) parts.push(injected);
      const pending = read(inbox);
      if (pending) {
        for (const line of pending.split("\n")) {
          if (!line.trim()) continue;
          try {
            const entry = JSON.parse(line);
            if (entry && typeof entry.text === "string") parts.push("- " + entry.text);
          } catch {
            // A malformed line costs one fact, not the whole recall.
          }
        }
      }
      return {
        content: [
          {
            type: "text",
            text: parts.join("\n").trim() || "No memories yet."
          }
        ],
        details: {}
      };
    }
  });
}
''';
