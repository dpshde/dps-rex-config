import { expect, test } from "bun:test"
import fs from "node:fs/promises"
import os from "node:os"
import path from "node:path"
import {
  SkillError,
  configFromHome,
  createSkill,
  joinSkill,
  replaceSkill,
  status,
  trashSkill,
  unjoinSkill,
} from "./skills-manager.js"

async function fixture() {
  const home = await fs.mkdtemp(path.join(os.tmpdir(), "skills-manager-"))
  const config = configFromHome(home)
  await fs.mkdir(config.source, { recursive: true })
  for (const agent of config.agents) {
    await fs.mkdir(path.dirname(agent.path), { recursive: true })
  }
  await writeSkill(config.source, "alpha", "Alpha skill.")
  await writeSkill(config.source, "beta", "Beta skill.")
  await fs.writeFile(path.join(config.source, "NOTES.md"), "keep\n")
  await fs.mkdir(path.join(config.source, ".trash"))
  return { home, config }
}

async function writeSkill(root, name, description) {
  const dir = path.join(root, name)
  await fs.mkdir(dir, { recursive: true })
  await fs.writeFile(
    path.join(dir, "SKILL.md"),
    "---\nname: " + name + "\ndescription: " + description + "\n---\n\n# " + name + "\n",
  )
  return dir
}

function cell(report, name, agentId) {
  const skill = report.skills.find((item) => item.name === name)
  if (!skill) throw new Error("missing skill " + name)
  return skill.cells[agentId].state
}

test("status tells link, copy, drift, local, other, and absent apart", async () => {
  const { config } = await fixture()
  const claude = config.agents[0].path
  const pi = config.agents[2].path
  await fs.mkdir(claude, { recursive: true })
  await fs.mkdir(pi, { recursive: true })
  await fs.symlink(path.join(config.source, "alpha"), path.join(claude, "alpha"))
  await writeSkill(claude, "beta", "Beta skill.")
  const drifted = await writeSkill(pi, "alpha", "Alpha skill.")
  await fs.writeFile(path.join(drifted, "extra.md"), "changed\n")
  await fs.writeFile(path.join(drifted, ".DS_Store"), "noise")
  const elsewhere = await writeSkill(path.join(path.dirname(pi), "vendor"), "paper", "Paper.")
  await fs.symlink(path.join(path.dirname(elsewhere), "paper"), path.join(pi, "paper"))
  await writeSkill(pi, "solo", "Only on pi.")

  const report = await status(config)

  expect(cell(report, "alpha", "claude")).toBe("link")
  expect(cell(report, "alpha", "codex")).toBe("absent")
  expect(cell(report, "alpha", "pi")).toBe("drift")
  expect(cell(report, "beta", "claude")).toBe("copy")
  expect(cell(report, "solo", "pi")).toBe("local")
  expect(cell(report, "solo", "claude")).toBe("absent")
  expect(cell(report, "paper", "pi")).toBe("other")
  expect(report.skills.find((skill) => skill.name === "alpha").description).toBe("Alpha skill.")
  expect(report.skills.some((skill) => skill.name === "NOTES.md")).toBe(false)
})

test("a matching copy ignores .DS_Store", async () => {
  const { config } = await fixture()
  const claude = config.agents[0].path
  await fs.mkdir(claude, { recursive: true })
  await writeSkill(claude, "alpha", "Alpha skill.")
  await fs.writeFile(path.join(claude, "alpha", ".DS_Store"), "local")
  await fs.writeFile(path.join(config.source, "alpha", ".DS_Store"), "source")

  const report = await status(config)
  expect(cell(report, "alpha", "claude")).toBe("copy")
})

test("a folder link counts every source skill as linked", async () => {
  const { config } = await fixture()
  await fs.symlink(config.source, config.agents[0].path)
  await fs.symlink(config.source, config.agents[1].path)

  const report = await status(config)
  expect(report.agents[0].mode).toBe("folder")
  expect(cell(report, "alpha", "claude")).toBe("link")
  expect(cell(report, "beta", "codex")).toBe("link")
  expect(report.skills.map((skill) => skill.name)).toEqual(["alpha", "beta"])
})

test("join links a skill and does not replace a copy", async () => {
  const { config } = await fixture()
  const pi = config.agents[2].path
  await joinSkill(config, "pi", "alpha")
  const linked = await fs.lstat(path.join(pi, "alpha"))
  expect(linked.isSymbolicLink()).toBe(true)
  expect(await fs.realpath(path.join(pi, "alpha"))).toBe(await fs.realpath(path.join(config.source, "alpha")))
  expect((await joinSkill(config, "pi", "alpha")).already).toBe(true)

  await fs.rm(path.join(pi, "alpha"))
  await writeSkill(pi, "alpha", "Alpha skill.")
  await expect(joinSkill(config, "pi", "alpha")).rejects.toThrow(SkillError)
  expect((await fs.lstat(path.join(pi, "alpha"))).isDirectory()).toBe(true)
})

test("join into a folder link changes nothing", async () => {
  const { config } = await fixture()
  await fs.symlink(config.source, config.agents[0].path)
  const before = await fs.readlink(config.agents[0].path)
  expect((await joinSkill(config, "claude", "alpha")).already).toBe(true)
  expect(await fs.readlink(config.agents[0].path)).toBe(before)
})

test("unjoin removes a link and leaves the source", async () => {
  const { config } = await fixture()
  await joinSkill(config, "pi", "alpha")
  await unjoinSkill(config, "pi", "alpha")
  await expect(fs.lstat(path.join(config.agents[2].path, "alpha"))).rejects.toMatchObject({ code: "ENOENT" })
  const source = await fs.readFile(path.join(config.source, "alpha", "SKILL.md"), "utf8")
  expect(source).toContain("name: alpha")
  await expect(unjoinSkill(config, "pi", "alpha")).rejects.toThrow(/does not have/)
})

test("unjoin refuses to delete a copy", async () => {
  const { config } = await fixture()
  await writeSkill(config.agents[2].path, "alpha", "Alpha skill.")
  await expect(unjoinSkill(config, "pi", "alpha")).rejects.toThrow(/own copy/)
  expect(await fs.readFile(path.join(config.agents[2].path, "alpha", "SKILL.md"), "utf8")).toContain("name: alpha")
})

test("unjoin splits a folder link and leaves the source intact", async () => {
  const { home, config } = await fixture()
  const sourceIno = (await fs.stat(config.source)).ino
  await fs.symlink(config.source, config.agents[0].path)
  await fs.symlink(config.source, config.agents[1].path)

  const result = await unjoinSkill(config, "claude", "beta")
  expect(result.split).toBe(true)

  const sourceAfter = await fs.stat(config.source)
  expect(sourceAfter.ino).toBe(sourceIno)
  expect(await fs.readFile(path.join(config.source, "beta", "SKILL.md"), "utf8")).toContain("name: beta")

  const claude = await fs.lstat(config.agents[0].path)
  expect(claude.isSymbolicLink()).toBe(false)
  expect(claude.isDirectory()).toBe(true)
  expect(await fs.realpath(path.join(config.agents[0].path, "alpha"))).toBe(await fs.realpath(path.join(config.source, "alpha")))
  expect(await fs.realpath(path.join(config.agents[0].path, "NOTES.md"))).toBe(await fs.realpath(path.join(config.source, "NOTES.md")))
  await expect(fs.lstat(path.join(config.agents[0].path, "beta"))).rejects.toMatchObject({ code: "ENOENT" })

  const codex = await fs.lstat(config.agents[1].path)
  expect(codex.isSymbolicLink()).toBe(true)
  expect(await fs.realpath(config.agents[1].path)).toBe(await fs.realpath(config.source))

  const report = await status(config)
  expect(cell(report, "beta", "claude")).toBe("absent")
  expect(cell(report, "beta", "codex")).toBe("link")
  expect(cell(report, "alpha", "claude")).toBe("link")
  expect(path.dirname(config.agents[0].path)).toBe(path.join(home, ".claude"))
})

test("new writes a template and rejects a bad or existing name", async () => {
  const { config } = await fixture()
  const file = await createSkill(config, "review-notes")
  const text = await fs.readFile(file, "utf8")
  expect(text).toContain("name: review-notes")
  expect(text).toContain("# Review Notes")
  await expect(createSkill(config, "review-notes")).rejects.toThrow(/already exists/)
  await expect(createSkill(config, "../alpha")).rejects.toThrow(SkillError)
  await expect(createSkill(config, "Bad Name")).rejects.toThrow(SkillError)
  await expect(createSkill(config, ".hidden")).rejects.toThrow(SkillError)
})

test("delete moves the skill to trash, drops links, and keeps copies", async () => {
  const { config } = await fixture()
  await joinSkill(config, "pi", "alpha")
  await writeSkill(config.agents[0].path, "alpha", "a private copy")
  const trashed = await trashSkill(config, "alpha")
  expect(await fs.realpath(path.dirname(trashed))).toBe(await fs.realpath(config.trash))
  expect(await fs.readFile(path.join(trashed, "SKILL.md"), "utf8")).toContain("name: alpha")
  await expect(fs.lstat(path.join(config.source, "alpha"))).rejects.toMatchObject({ code: "ENOENT" })
  await expect(fs.lstat(path.join(config.agents[2].path, "alpha"))).rejects.toMatchObject({ code: "ENOENT" })
  expect(await fs.readFile(path.join(config.agents[0].path, "alpha", "SKILL.md"), "utf8")).toContain("private copy")
  expect(await fs.readFile(path.join(config.source, "beta", "SKILL.md"), "utf8")).toContain("name: beta")
})

test("replace swaps a copy for the source link and leaves an outside target", async () => {
  const { config } = await fixture()
  const pi = config.agents[2].path
  const drifted = await writeSkill(pi, "alpha", "Alpha skill.")
  await fs.writeFile(path.join(drifted, "notes.md"), "local notes\n")
  const elsewhere = await writeSkill(path.join(path.dirname(pi), "vendor"), "alpha", "outside")
  await fs.symlink(elsewhere, path.join(pi, "beta"))

  await replaceSkill(config, "pi", "alpha")
  expect((await fs.lstat(path.join(pi, "alpha"))).isSymbolicLink()).toBe(true)
  expect(await fs.realpath(path.join(pi, "alpha"))).toBe(await fs.realpath(path.join(config.source, "alpha")))
  expect(await fs.readFile(path.join(config.source, "alpha", "SKILL.md"), "utf8")).toContain("name: alpha")
  await expect(fs.lstat(path.join(pi, "alpha", "notes.md"))).rejects.toMatchObject({ code: "ENOENT" })

  await replaceSkill(config, "pi", "beta")
  expect(await fs.realpath(path.join(pi, "beta"))).toBe(await fs.realpath(path.join(config.source, "beta")))
  expect(await fs.readFile(path.join(elsewhere, "SKILL.md"), "utf8")).toContain("outside")
})

test("replace refuses a whole-folder link", async () => {
  const { config } = await fixture()
  await fs.symlink(config.source, config.agents[0].path)
  await expect(replaceSkill(config, "claude", "alpha")).rejects.toThrow(/whole source/)
  expect((await fs.lstat(config.agents[0].path)).isSymbolicLink()).toBe(true)
  expect(await fs.readFile(path.join(config.source, "alpha", "SKILL.md"), "utf8")).toContain("name: alpha")
})

test("the command refuses replace until --yes", async () => {
  const { home, config } = await fixture()
  const pi = config.agents[2].path
  await writeSkill(pi, "alpha", "Alpha skill.")
  const script = new URL("./skills-manager.js", import.meta.url).pathname
  const env = { ...process.env, SKILLS_MANAGER_HOME: home }
  const denied = Bun.spawn({
    cmd: [process.execPath, script, "replace", "pi", "alpha"],
    env,
    stdout: "pipe",
    stderr: "pipe",
  })
  expect(await denied.exited).toBe(1)
  expect(await new Response(denied.stderr).text()).toContain("--yes")
  expect((await fs.lstat(path.join(pi, "alpha"))).isDirectory()).toBe(true)
})

test("the command refuses delete until --yes", async () => {
  const { home, config } = await fixture()
  const script = new URL("./skills-manager.js", import.meta.url).pathname
  const env = { ...process.env, SKILLS_MANAGER_HOME: home }
  const denied = Bun.spawn({
    cmd: [process.execPath, script, "delete", "alpha"],
    env,
    stdout: "pipe",
    stderr: "pipe",
  })
  const deniedErr = await new Response(denied.stderr).text()
  expect(await denied.exited).toBe(1)
  expect(deniedErr).toContain("--yes")
  expect(await fs.readFile(path.join(config.source, "alpha", "SKILL.md"), "utf8")).toContain("name: alpha")

  const allowed = Bun.spawn({
    cmd: [process.execPath, script, "delete", "alpha", "--yes"],
    env,
    stdout: "pipe",
    stderr: "pipe",
  })
  expect(await allowed.exited).toBe(0)
  await expect(fs.lstat(path.join(config.source, "alpha"))).rejects.toMatchObject({ code: "ENOENT" })
})
