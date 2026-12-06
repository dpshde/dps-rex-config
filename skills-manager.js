#!/usr/bin/env bun
// File operations for the Rex skills manager.
//
// One source folder holds the skills. Join points an agent's skill name at
// that folder with a symlink. Unjoin removes the link and never deletes the
// source. If an agent's skills path is itself a symlink to the source, the
// first unjoin turns it into a directory of per-skill links and leaves the
// unjoined name out.
//
// Rex Lua confirms with the person, then calls this script. Tests call the
// exported functions with a config rooted in a temp directory.

import { createHash } from "node:crypto"
import fs from "node:fs/promises"
import os from "node:os"
import path from "node:path"

export class SkillError extends Error {}

const NAME = /^[a-z0-9]+(?:-[a-z0-9]+)*$/

export function configFromHome(home) {
  return {
    source: path.join(home, ".agents", "skills"),
    trash: path.join(home, ".agents", "skills", ".trash"),
    agents: [
      { id: "claude", label: "Claude", path: path.join(home, ".claude", "skills") },
      { id: "codex", label: "Codex", path: path.join(home, ".codex", "skills") },
      { id: "pi", label: "pi", path: path.join(home, ".pi", "agent", "skills") },
      { id: "grok", label: "Grok", path: path.join(home, ".grok", "skills") },
      { id: "agy", label: "AGY", path: path.join(home, ".gemini", "config", "skills") },
    ],
  }
}

function assertSkillName(name) {
  if (typeof name !== "string" || !NAME.test(name)) {
    throw new SkillError("skill name must be kebab-case, such as review-notes")
  }
}

function childPath(parent, name) {
  assertSkillName(name)
  const root = path.resolve(parent)
  const full = path.resolve(root, name)
  if (path.dirname(full) !== root) {
    throw new SkillError("skill name escapes its folder")
  }
  return full
}

function agentById(config, agentId) {
  const agent = config.agents.find((item) => item.id === agentId)
  if (!agent) throw new SkillError("unknown agent " + agentId)
  return agent
}

async function canonical(file) {
  const resolved = path.resolve(file)
  try {
    return await fs.realpath(resolved)
  } catch (error) {
    if (error.code !== "ENOENT") throw error
  }
  const parent = path.dirname(resolved)
  if (parent === resolved) return resolved
  return path.join(await canonical(parent), path.basename(resolved))
}

async function exists(file) {
  try {
    await fs.lstat(file)
    return true
  } catch (error) {
    if (error.code === "ENOENT") return false
    throw error
  }
}

async function skillFile(dir) {
  const file = path.join(dir, "SKILL.md")
  try {
    const st = await fs.stat(file)
    if (st.isFile()) return file
  } catch (error) {
    if (error.code !== "ENOENT") throw error
  }
  return null
}

function descriptionFrom(text) {
  const front = text.match(/^---\r?\n([\s\S]*?)\r?\n---/)
  if (!front) return ""
  const line = front[1].match(/^description:\s*(.+)$/m)
  if (!line) return ""
  return line[1].trim().replace(/^["']|["']$/g, "").replace(/\s+/g, " ").slice(0, 80)
}

async function readDescription(file) {
  if (!file) return ""
  const text = await fs.readFile(file, "utf8")
  return descriptionFrom(text.slice(0, 2000))
}

async function treeHash(root) {
  const lines = []
  async function walk(dir, prefix) {
    const dirents = await fs.readdir(dir, { withFileTypes: true })
    dirents.sort((a, b) => (a.name < b.name ? -1 : a.name > b.name ? 1 : 0))
    for (const dirent of dirents) {
      if (dirent.name === ".DS_Store") continue
      const rel = prefix ? prefix + "/" + dirent.name : dirent.name
      const full = path.join(dir, dirent.name)
      if (dirent.isSymbolicLink()) {
        lines.push("link " + rel + " " + (await fs.readlink(full)))
      } else if (dirent.isDirectory()) {
        lines.push("dir " + rel)
        await walk(full, rel)
      } else if (dirent.isFile()) {
        const buf = await fs.readFile(full)
        lines.push("file " + rel + " " + createHash("sha256").update(buf).digest("hex"))
      }
    }
  }
  await walk(root, "")
  return createHash("sha256").update(lines.join("\n")).digest("hex")
}

async function agentMode(agentPath, sourceReal) {
  let st
  try {
    st = await fs.lstat(agentPath)
  } catch (error) {
    if (error.code === "ENOENT") return { mode: "missing" }
    throw error
  }
  if (st.isSymbolicLink()) {
    let target
    try {
      target = await fs.realpath(agentPath)
    } catch (error) {
      if (error.code === "ENOENT") return { mode: "broken" }
      throw error
    }
    if (target === sourceReal) return { mode: "folder" }
    return { mode: "directory", via: target }
  }
  if (st.isDirectory()) return { mode: "directory" }
  return { mode: "broken" }
}

async function classify(agentPath, sourceReal, name, inSource) {
  const entry = path.join(agentPath, name)
  let st
  try {
    st = await fs.lstat(entry)
  } catch (error) {
    if (error.code === "ENOENT") return { state: "absent" }
    throw error
  }
  if (st.isSymbolicLink()) {
    let target
    try {
      target = await fs.realpath(entry)
    } catch (error) {
      if (error.code === "ENOENT") return { state: "broken" }
      throw error
    }
    if (target === path.join(sourceReal, name)) return { state: "link" }
    return cellOf("other", await skillFile(entry))
  }
  if (!st.isDirectory()) return { state: "other" }
  const file = await skillFile(entry)
  if (!inSource) return cellOf("local", file)
  const sourceSkill = path.join(sourceReal, name)
  const same = (await treeHash(entry)) === (await treeHash(sourceSkill))
  return cellOf(same ? "copy" : "drift", file)
}

function cellOf(state, file) {
  if (file) return { state, file }
  return { state }
}

async function listSkillNames(dir) {
  let dirents
  try {
    dirents = await fs.readdir(dir, { withFileTypes: true })
  } catch (error) {
    if (error.code === "ENOENT") return []
    throw error
  }
  const names = []
  for (const dirent of dirents) {
    if (!NAME.test(dirent.name)) continue
    const full = path.join(dir, dirent.name)
    if (dirent.isSymbolicLink()) {
      const file = await skillFile(full)
      if (file || !(await targetExists(full))) names.push(dirent.name)
      continue
    }
    if (dirent.isDirectory() && (await skillFile(full))) names.push(dirent.name)
  }
  return names
}

async function targetExists(file) {
  try {
    await fs.stat(file)
    return true
  } catch (error) {
    if (error.code === "ENOENT") return false
    throw error
  }
}

export async function status(config) {
  let sourceReal
  try {
    sourceReal = await fs.realpath(config.source)
  } catch (error) {
    if (error.code === "ENOENT") throw new SkillError("source folder is missing: " + config.source)
    throw error
  }

  const sourceNames = await listSkillNames(sourceReal)
  const sourceSet = new Set(sourceNames)
  const agents = []
  const names = new Set(sourceNames)
  const perAgent = new Map()

  for (const agent of config.agents) {
    const mode = await agentMode(agent.path, sourceReal)
    agents.push({ id: agent.id, label: agent.label, path: agent.path, mode: mode.mode })
    const cells = new Map()
    if (mode.mode === "folder") {
      for (const name of sourceNames) cells.set(name, { state: "link" })
    } else if (mode.mode === "directory") {
      const listDir = mode.via || agent.path
      for (const name of await listSkillNames(listDir)) {
        names.add(name)
        cells.set(name, await classify(listDir, sourceReal, name, sourceSet.has(name)))
      }
    }
    perAgent.set(agent.id, cells)
  }

  const skills = []
  for (const name of [...names].sort()) {
    const inSource = sourceSet.has(name)
    const dir = path.join(sourceReal, name)
    const file = inSource ? await skillFile(dir) : null
    const cells = {}
    let fallback = null
    for (const agent of config.agents) {
      const found = perAgent.get(agent.id).get(name)
      const cell = found || { state: "absent" }
      cells[agent.id] = cell
      if (!fallback && cell.file) fallback = cell.file
    }
    const row = {
      name,
      description: await readDescription(file || fallback),
      inSource,
      cells,
    }
    const openFile = file || fallback
    if (openFile) {
      row.file = openFile
      row.dir = path.dirname(openFile)
    }
    skills.push(row)
  }

  return { source: sourceReal, trash: path.resolve(config.trash), agents, skills }
}

async function requireSourceSkill(sourceReal, name) {
  const dir = childPath(sourceReal, name)
  const file = await skillFile(dir)
  if (!file) throw new SkillError(name + " is not a skill in the source")
  return dir
}

export async function joinSkill(config, agentId, name) {
  assertSkillName(name)
  const agent = agentById(config, agentId)
  const sourceReal = await sourceRealOf(config)
  const sourceSkill = await requireSourceSkill(sourceReal, name)
  const mode = await agentMode(agent.path, sourceReal)
  if (mode.mode === "folder") return { linked: false, already: true }
  if (mode.mode === "broken") {
    throw new SkillError(agent.label + "'s skills folder is not a directory")
  }
  if (mode.mode === "missing") {
    const parent = path.dirname(agent.path)
    if (!(await exists(parent))) {
      throw new SkillError(agent.label + "'s skills folder cannot be created. Missing " + parent)
    }
    await fs.mkdir(agent.path)
  }

  const dest = childPath(mode.via || agent.path, name)
  let st
  try {
    st = await fs.lstat(dest)
  } catch (error) {
    if (error.code !== "ENOENT") throw error
  }
  if (st) {
    if (st.isSymbolicLink()) {
      try {
        if ((await fs.realpath(dest)) === sourceSkill) return { linked: false, already: true }
      } catch (error) {
        if (error.code !== "ENOENT") throw error
      }
      throw new SkillError(agent.label + " already has a link named " + name + ". Unjoin it before linking the source.")
    }
    throw new SkillError(agent.label + " has its own folder named " + name + ". Move that copy aside before linking.")
  }
  await fs.symlink(sourceSkill, dest)
  return { linked: true, already: false }
}

export async function unjoinSkill(config, agentId, name) {
  assertSkillName(name)
  const agent = agentById(config, agentId)
  const sourceReal = await sourceRealOf(config)
  const mode = await agentMode(agent.path, sourceReal)
  if (mode.mode === "missing") throw new SkillError(agent.label + " has no skills folder")
  if (mode.mode === "broken") throw new SkillError(agent.label + "'s skills folder is a broken link")
  if (mode.mode === "folder") return splitFolderLink(agent.path, sourceReal, name)

  const dest = childPath(mode.via || agent.path, name)
  let st
  try {
    st = await fs.lstat(dest)
  } catch (error) {
    if (error.code === "ENOENT") throw new SkillError(agent.label + " does not have " + name)
    throw error
  }
  if (!st.isSymbolicLink()) {
    throw new SkillError(agent.label + " has its own copy of " + name + ". Unjoin only removes a link.")
  }
  await fs.unlink(dest)
  return { removed: true, split: false }
}

function isInside(child, parent) {
  const root = path.resolve(parent)
  const full = path.resolve(child)
  return full === root || full.startsWith(root + path.sep)
}

export async function replaceSkill(config, agentId, name) {
  assertSkillName(name)
  const agent = agentById(config, agentId)
  const sourceReal = await sourceRealOf(config)
  const sourceSkill = await requireSourceSkill(sourceReal, name)
  const mode = await agentMode(agent.path, sourceReal)
  if (mode.mode === "folder") {
    throw new SkillError(agent.label + " already points at the whole source")
  }
  if (mode.mode !== "directory") {
    throw new SkillError(agent.label + " has no skills folder to replace into")
  }

  const root = mode.via || agent.path
  const dest = childPath(root, name)
  let st
  try {
    st = await fs.lstat(dest)
  } catch (error) {
    if (error.code === "ENOENT") throw new SkillError(agent.label + " does not have " + name)
    throw error
  }
  if (st.isSymbolicLink()) {
    try {
      if ((await fs.realpath(dest)) === sourceSkill) return { replaced: false, already: true }
    } catch (error) {
      if (error.code !== "ENOENT") throw error
    }
    await fs.unlink(dest)
  } else if (st.isDirectory()) {
    const destReal = await fs.realpath(dest)
    if (isInside(destReal, sourceReal)) throw new SkillError("refusing to replace the source")
    const rootReal = await fs.realpath(root)
    if (!isInside(destReal, rootReal)) {
      throw new SkillError("refusing to replace " + name + " outside " + agent.label)
    }
    await fs.rm(dest, { recursive: true })
  } else {
    throw new SkillError(agent.label + " has " + name + " and it is not a skill folder")
  }
  await fs.symlink(sourceSkill, dest)
  return { replaced: true, already: false }
}

async function splitFolderLink(agentPath, sourceReal, name) {
  const link = await fs.lstat(agentPath)
  if (!link.isSymbolicLink()) {
    throw new SkillError("refusing to replace a real skills folder")
  }
  if ((await fs.realpath(agentPath)) !== sourceReal) {
    throw new SkillError("refusing to split a folder that does not point at the source")
  }
  await requireSourceSkill(sourceReal, name)

  const parent = path.dirname(agentPath)
  const backup = path.join(parent, ".skills-manager-previous")
  const staging = path.join(parent, ".skills-manager-next")
  if (await exists(backup)) {
    throw new SkillError("a previous unjoin left " + backup + ". Move it aside, then unjoin again.")
  }
  if (await exists(staging)) await fs.rm(staging, { recursive: true })

  await fs.mkdir(staging)
  try {
    const dirents = await fs.readdir(sourceReal, { withFileTypes: true })
    let skipped = false
    for (const dirent of dirents) {
      if (dirent.name === name) {
        skipped = true
        continue
      }
      await fs.symlink(path.join(sourceReal, dirent.name), path.join(staging, dirent.name))
    }
    if (!skipped) throw new SkillError(name + " is not in the source")

    await fs.rename(agentPath, backup)
    try {
      await fs.rename(staging, agentPath)
    } catch (error) {
      await fs.rename(backup, agentPath)
      throw error
    }
    const replaced = await fs.lstat(backup)
    if (!replaced.isSymbolicLink()) {
      throw new SkillError("refusing to delete " + backup + " because it is not the old folder link")
    }
    await fs.unlink(backup)
  } catch (error) {
    if (await exists(staging)) await fs.rm(staging, { recursive: true })
    throw error
  }
  return { removed: true, split: true }
}

function titleFromName(name) {
  return name
    .split("-")
    .map((word) => word.charAt(0).toUpperCase() + word.slice(1))
    .join(" ")
}

export function templateFor(name) {
  const title = titleFromName(name)
  return (
    "---\n" +
    "name: " + name + "\n" +
    "description: Describe when to use " + title + ".\n" +
    "---\n\n" +
    "# " + title + "\n"
  )
}

async function sourceRealOf(config) {
  try {
    return await fs.realpath(config.source)
  } catch (error) {
    if (error.code === "ENOENT") throw new SkillError("source folder is missing: " + config.source)
    throw error
  }
}

export async function createSkill(config, name) {
  assertSkillName(name)
  const sourceReal = await sourceRealOf(config)
  const dir = childPath(sourceReal, name)
  if (await exists(dir)) throw new SkillError(name + " already exists in the source")
  await fs.mkdir(dir)
  const file = path.join(dir, "SKILL.md")
  await fs.writeFile(file, templateFor(name))
  return file
}

async function removeLinksTo(config, sourceReal, name) {
  const sourceSkill = path.join(sourceReal, name)
  for (const agent of config.agents) {
    const mode = await agentMode(agent.path, sourceReal)
    if (mode.mode !== "directory") continue
    const dest = path.join(mode.via || agent.path, name)
    let st
    try {
      st = await fs.lstat(dest)
    } catch (error) {
      if (error.code === "ENOENT") continue
      throw error
    }
    if (!st.isSymbolicLink()) continue
    const raw = await fs.readlink(dest)
    const abs = path.resolve(path.dirname(dest), raw)
    if (abs === sourceSkill) await fs.unlink(dest)
  }
}

export async function trashSkill(config, name) {
  assertSkillName(name)
  const sourceReal = await sourceRealOf(config)
  const dir = await requireSourceSkill(sourceReal, name)
  const trash = await canonical(config.trash)
  const trashRoot = path.join(sourceReal, ".trash")
  if (trash !== trashRoot) throw new SkillError("trash must stay at " + trashRoot)
  await fs.mkdir(trash, { recursive: true })

  const stamp = new Date().toISOString().replace(/[-:]/g, "").replace(/\.\d+Z$/, "Z")
  let dest = path.join(trash, name + "-" + stamp)
  if (await exists(dest)) dest = dest + "-" + process.pid
  await fs.rename(dir, dest)
  await removeLinksTo(config, sourceReal, name)
  return dest
}

function homeDir() {
  return process.env.SKILLS_MANAGER_HOME || os.homedir()
}

async function main() {
  const [command, first, second, third] = process.argv.slice(2)
  const config = configFromHome(homeDir())
  if (command === "status") {
    process.stdout.write(JSON.stringify(await status(config), null, 2) + "\n")
    return
  }
  if (command === "join") {
    const result = await joinSkill(config, first, second)
    process.stdout.write((result.already ? "already linked " : "linked ") + first + " " + second + "\n")
    return
  }
  if (command === "unjoin") {
    const result = await unjoinSkill(config, first, second)
    process.stdout.write((result.split ? "split and unjoined " : "unjoined ") + first + " " + second + "\n")
    return
  }
  if (command === "replace") {
    if (third !== "--yes") {
      throw new SkillError("replace " + second + " on " + first + " was not confirmed. Pass --yes after confirming.")
    }
    await replaceSkill(config, first, second)
    process.stdout.write("replaced " + first + " " + second + "\n")
    return
  }
  if (command === "new") {
    process.stdout.write((await createSkill(config, first)) + "\n")
    return
  }
  if (command === "delete") {
    if (second !== "--yes") {
      throw new SkillError("delete " + first + " was not confirmed. Pass --yes after confirming.")
    }
    process.stdout.write((await trashSkill(config, first)) + "\n")
    return
  }
  process.stderr.write("usage: skills-manager.js status | join <agent> <skill> | unjoin <agent> <skill> | replace <agent> <skill> --yes | new <skill> | delete <skill> --yes\n")
  process.exit(2)
}

if (import.meta.main) {
  main().catch((error) => {
    const message = error instanceof Error ? error.message : String(error)
    process.stderr.write(message + "\n")
    process.exit(1)
  })
}
