package com.anas.castle;

import org.bukkit.Bukkit;
import org.bukkit.ChatColor;
import org.bukkit.Chunk;
import org.bukkit.Location;
import org.bukkit.command.Command;
import org.bukkit.command.CommandSender;
import org.bukkit.configuration.file.FileConfiguration;
import org.bukkit.configuration.file.YamlConfiguration;
import org.bukkit.entity.Player;
import org.bukkit.event.EventHandler;
import org.bukkit.event.Listener;
import org.bukkit.event.block.BlockBreakEvent;
import org.bukkit.event.block.BlockPlaceEvent;
import org.bukkit.event.entity.PlayerDeathEvent;
import org.bukkit.event.player.AsyncPlayerChatEvent;
import org.bukkit.event.player.PlayerJoinEvent;
import org.bukkit.plugin.java.JavaPlugin;
import org.bukkit.scoreboard.DisplaySlot;
import org.bukkit.scoreboard.Objective;
import org.bukkit.scoreboard.Scoreboard;
import org.bukkit.scoreboard.ScoreboardManager;

import java.io.File;
import java.io.IOException;
import java.io.OutputStream;
import java.net.HttpURLConnection;
import java.net.URL;
import java.nio.charset.StandardCharsets;
import java.util.*;

public class CastleCorePlugin extends JavaPlugin implements Listener {

    private final Map<UUID, String> playerRanks = new HashMap<>();
    private final Map<UUID, String> playerClans = new HashMap<>();
    private final Map<String, Set<UUID>> clanMembers = new HashMap<>();
    private final Map<String, UUID> clanLeaders = new HashMap<>();
    private final Map<UUID, String> pendingInvites = new HashMap<>();
    private final Map<String, String> claimedCastles = new HashMap<>(); // chunkKey -> clanName
    private final Map<String, Location> castleHomes = new HashMap<>();
    private final Map<String, Boolean> castleRaidMode = new HashMap<>();
    private final Map<String, String> activeRaids = new HashMap<>(); // targetClan -> attackerClan
    private final Map<String, String> skbinScripts = new LinkedHashMap<>();

    private String discordWebhookUrl = "";
    private File skbinFile;
    private FileConfiguration skbinConfig;

    @Override
    public void onEnable() {
        saveDefaultConfig();
        setupSkbinStorage();
        loadData();

        Bukkit.getPluginManager().registerEvents(this, this);
        Bukkit.getScheduler().runTaskTimer(this, this::updateAllScoreboards, 20L, 40L);

        getLogger().info("CastleCore v1.1.0 enabled!");
    }

    @Override
    public void onDisable() {
        saveData();
        getLogger().info("CastleCore disabled!");
    }

    private void setupSkbinStorage() {
        skbinFile = new File(getDataFolder(), "skbin.yml");
        if (!skbinFile.exists()) {
            try {
                skbinFile.getParentFile().mkdirs();
                skbinFile.createNewFile();
            } catch (IOException e) {
                getLogger().warning("Could not create skbin.yml");
            }
        }
        skbinConfig = YamlConfiguration.loadConfiguration(skbinFile);
    }

    private void loadData() {
        FileConfiguration cfg = getConfig();
        discordWebhookUrl = cfg.getString("discord-webhook", "");

        if (cfg.isConfigurationSection("ranks")) {
            for (String key : cfg.getConfigurationSection("ranks").getKeys(false)) {
                playerRanks.put(UUID.fromString(key), cfg.getString("ranks." + key, "Member"));
            }
        }
        if (cfg.isConfigurationSection("clans")) {
            for (String clan : cfg.getConfigurationSection("clans").getKeys(false)) {
                String leaderStr = cfg.getString("clans." + clan + ".leader");
                if (leaderStr != null) {
                    clanLeaders.put(clan.toLowerCase(), UUID.fromString(leaderStr));
                }
                List<String> members = cfg.getStringList("clans." + clan + ".members");
                Set<UUID> set = new HashSet<>();
                for (String m : members) {
                    UUID uuid = UUID.fromString(m);
                    set.add(uuid);
                    playerClans.put(uuid, clan.toLowerCase());
                }
                clanMembers.put(clan.toLowerCase(), set);
                castleRaidMode.put(clan.toLowerCase(), cfg.getBoolean("clans." + clan + ".raid", false));
            }
        }
        if (cfg.isConfigurationSection("claims")) {
            for (String key : cfg.getConfigurationSection("claims").getKeys(false)) {
                claimedCastles.put(key, cfg.getString("claims." + key));
            }
        }

        skbinScripts.clear();
        if (skbinConfig.isConfigurationSection("scripts")) {
            for (String name : skbinConfig.getConfigurationSection("scripts").getKeys(false)) {
                skbinScripts.put(name.toLowerCase(), skbinConfig.getString("scripts." + name));
            }
        }
        if (skbinScripts.isEmpty()) {
            skbinScripts.put("day", "time set day");
            skbinScripts.put("clearweather", "weather clear");
            saveSkbin();
        }
    }

    private void saveData() {
        FileConfiguration cfg = getConfig();
        cfg.set("discord-webhook", discordWebhookUrl);

        cfg.set("ranks", null);
        for (Map.Entry<UUID, String> e : playerRanks.entrySet()) {
            cfg.set("ranks." + e.getKey(), e.getValue());
        }
        cfg.set("clans", null);
        for (String clan : clanMembers.keySet()) {
            UUID leader = clanLeaders.get(clan);
            if (leader != null) cfg.set("clans." + clan + ".leader", leader.toString());
            List<String> list = new ArrayList<>();
            for (UUID u : clanMembers.get(clan)) list.add(u.toString());
            cfg.set("clans." + clan + ".members", list);
            cfg.set("clans." + clan + ".raid", castleRaidMode.getOrDefault(clan, false));
        }
        cfg.set("claims", null);
        for (Map.Entry<String, String> e : claimedCastles.entrySet()) {
            cfg.set("claims." + e.getKey(), e.getValue());
        }
        saveConfig();
        saveSkbin();
    }

    private void saveSkbin() {
        skbinConfig.set("scripts", null);
        for (Map.Entry<String, String> e : skbinScripts.entrySet()) {
            skbinConfig.set("scripts." + e.getKey(), e.getValue());
        }
        try {
            skbinConfig.save(skbinFile);
        } catch (IOException e) {
            getLogger().warning("Could not save skbin.yml");
        }
    }

    private void sendDiscordMessage(String message) {
        if (discordWebhookUrl == null || discordWebhookUrl.isEmpty() || !discordWebhookUrl.startsWith("http")) {
            return;
        }
        Bukkit.getScheduler().runTaskAsynchronously(this, () -> {
            try {
                URL url = new URL(discordWebhookUrl);
                HttpURLConnection conn = (HttpURLConnection) url.openConnection();
                conn.setRequestMethod("POST");
                conn.setRequestProperty("Content-Type", "application/json");
                conn.setDoOutput(true);

                String safe = message.replace("\\", "\\\\").replace("\"", "\\\"");
                String json = "{\"content\": \"" + safe + "\"}";

                try (OutputStream os = conn.getOutputStream()) {
                    os.write(json.getBytes(StandardCharsets.UTF_8));
                }
                conn.getInputStream().close();
            } catch (Exception e) {
                getLogger().warning("Discord webhook error: " + e.getMessage());
            }
        });
    }

    private void transferTerritory(String targetClan, String winnerClan, Location fightLocation) {
        String key = chunkKey(fightLocation);
        if (targetClan.equalsIgnoreCase(claimedCastles.get(key))) {
            claimedCastles.put(key, winnerClan);
        }
        // Transfer any nearby claimed chunks from the losing clan around the battle
        Chunk center = fightLocation.getChunk();
        for (int dx = -1; dx <= 1; dx++) {
            for (int dz = -1; dz <= 1; dz++) {
                String k = fightLocation.getWorld().getName() + ":" + (center.getX() + dx) + ":" + (center.getZ() + dz);
                if (targetClan.equalsIgnoreCase(claimedCastles.get(k))) {
                    claimedCastles.put(k, winnerClan);
                }
            }
        }
        activeRaids.remove(targetClan);
        castleRaidMode.put(targetClan, false);
        saveData();
        updateAllScoreboards();
    }

    private String getRank(UUID uuid) {
        return playerRanks.getOrDefault(uuid, "Member");
    }

    private String getClan(UUID uuid) {
        return playerClans.getOrDefault(uuid, "None");
    }

    private String chunkKey(Location loc) {
        Chunk c = loc.getChunk();
        return loc.getWorld().getName() + ":" + c.getX() + ":" + c.getZ();
    }

    private void updateAllScoreboards() {
        for (Player p : Bukkit.getOnlinePlayers()) {
            updateScoreboard(p);
        }
    }

    private void updateScoreboard(Player p) {
        ScoreboardManager manager = Bukkit.getScoreboardManager();
        if (manager == null) return;

        Scoreboard board = manager.getNewScoreboard();
        Objective obj = board.registerNewObjective("castleboard", "dummy",
                ChatColor.GOLD + "" + ChatColor.BOLD + "CASTLE CORE");
        obj.setDisplaySlot(DisplaySlot.SIDEBAR);

        String rank = getRank(p.getUniqueId());
        String clan = getClan(p.getUniqueId());
        String areaOwner = claimedCastles.getOrDefault(chunkKey(p.getLocation()), "Wilderness");

        obj.getScore(ChatColor.GRAY + "----------------").setScore(7);
        obj.getScore(ChatColor.YELLOW + "Player: " + ChatColor.WHITE + p.getName()).setScore(6);
        obj.getScore(ChatColor.AQUA + "Rank: " + ChatColor.WHITE + rank).setScore(5);
        obj.getScore(ChatColor.GREEN + "Clan: " + ChatColor.WHITE + clan).setScore(4);
        obj.getScore(ChatColor.LIGHT_PURPLE + "Area: " + ChatColor.WHITE + areaOwner).setScore(3);
        obj.getScore(ChatColor.RED + "Online: " + ChatColor.WHITE + Bukkit.getOnlinePlayers().size()).setScore(2);
        obj.getScore(ChatColor.DARK_GRAY + "---------------- ").setScore(1);

        p.setScoreboard(board);
    }

    @EventHandler
    public void onJoin(PlayerJoinEvent e) {
        playerRanks.putIfAbsent(e.getPlayer().getUniqueId(), "Member");
        updateScoreboard(e.getPlayer());
    }

    @EventHandler
    public void onChat(AsyncPlayerChatEvent e) {
        Player p = e.getPlayer();
        String rank = getRank(p.getUniqueId());
        String clan = getClan(p.getUniqueId());
        String clanTag = clan.equals("None") ? "" : ChatColor.GREEN + "[" + clan.toUpperCase() + "] ";
        e.setFormat(clanTag + ChatColor.AQUA + "[" + rank + "] " + ChatColor.WHITE + p.getName() + ": " + e.getMessage());
    }

    @EventHandler
    public void onPlayerDeath(PlayerDeathEvent e) {
        Player victim = e.getEntity();
        Player killer = victim.getKiller();
        if (killer == null) return;

        String victimClan = playerClans.get(victim.getUniqueId());
        String killerClan = playerClans.get(killer.getUniqueId());
        if (victimClan == null || killerClan == null) return;

        // If killer's clan is raiding victim's clan and killed them during the raid
        if (killerClan.equalsIgnoreCase(activeRaids.get(victimClan))) {
            transferTerritory(victimClan, killerClan, victim.getLocation());
            Bukkit.broadcastMessage(ChatColor.GOLD + "[RAID] Clan " + killerClan.toUpperCase()
                    + " defeated " + victimClan.toUpperCase() + " and captured the battle area!");
            sendDiscordMessage("RAID WON: Clan **" + killerClan.toUpperCase() + "** captured territory from **" + victimClan.toUpperCase() + "**!");
        }
    }

    @EventHandler
    public void onBreak(BlockBreakEvent e) {
        String owner = claimedCastles.get(chunkKey(e.getBlock().getLocation()));
        if (owner == null) return;
        if (castleRaidMode.getOrDefault(owner, false)) return;

        String playerClan = playerClans.get(e.getPlayer().getUniqueId());
        if (!owner.equalsIgnoreCase(playerClan) && !e.getPlayer().isOp()) {
            e.setCancelled(true);
            e.getPlayer().sendMessage(ChatColor.RED + "This castle is protected by clan " + owner + "!");
        }
    }

    @EventHandler
    public void onPlace(BlockPlaceEvent e) {
        String owner = claimedCastles.get(chunkKey(e.getBlock().getLocation()));
        if (owner == null) return;
        if (castleRaidMode.getOrDefault(owner, false)) return;

        String playerClan = playerClans.get(e.getPlayer().getUniqueId());
        if (!owner.equalsIgnoreCase(playerClan) && !e.getPlayer().isOp()) {
            e.setCancelled(true);
            e.getPlayer().sendMessage(ChatColor.RED + "You cannot build inside clan " + owner + "'s castle!");
        }
    }

    @Override
    public boolean onCommand(CommandSender sender, Command command, String label, String[] args) {
        String cmd = command.getName().toLowerCase();

        if (cmd.equals("discord")) {
            if (!sender.isOp()) {
                sender.sendMessage(ChatColor.RED + "OP required.");
                return true;
            }
            if (args.length == 2 && args[0].equalsIgnoreCase("set")) {
                discordWebhookUrl = args[1];
                saveData();
                sendDiscordMessage("CastleCore connected to Discord!");
                sender.sendMessage(ChatColor.GREEN + "Discord webhook saved and tested!");
                return true;
            }
            sender.sendMessage(ChatColor.YELLOW + "Usage: /discord set <webhook_url>");
            return true;
        }

        if (cmd.equals("skbin")) {
            if (!sender.isOp()) {
                sender.sendMessage(ChatColor.RED + "OP required for skbin.");
                return true;
            }
            if (args.length == 0) {
                sender.sendMessage(ChatColor.GOLD + "SKBIN: /skbin <list|add|run|reload>");
                return true;
            }
            String sub = args[0].toLowerCase();
            if (sub.equals("list")) {
                sender.sendMessage(ChatColor.YELLOW + "Scripts: " + String.join(", ", skbinScripts.keySet()));
                return true;
            }
            if (sub.equals("reload")) {
                loadData();
                sender.sendMessage(ChatColor.GREEN + "Reloaded skbin scripts.");
                return true;
            }
            if (sub.equals("add") && args.length >= 3) {
                String name = args[1].toLowerCase();
                String commandLine = String.join(" ", Arrays.copyOfRange(args, 2, args.length));
                skbinScripts.put(name, commandLine);
                saveSkbin();
                sender.sendMessage(ChatColor.GREEN + "Saved script '" + name + "': " + commandLine);
                return true;
            }
            if (sub.equals("run") && args.length >= 2) {
                String name = args[1].toLowerCase();
                String commandLine = skbinScripts.get(name);
                if (commandLine == null) {
                    sender.sendMessage(ChatColor.RED + "Script not found: " + name);
                    return true;
                }
                Bukkit.dispatchCommand(Bukkit.getConsoleSender(), commandLine);
                sender.sendMessage(ChatColor.GREEN + "Executed skbin script: " + name);
                return true;
            }
            sender.sendMessage(ChatColor.RED + "Usage: /skbin <list|add|run|reload>");
            return true;
        }

        if (cmd.equals("rank")) {
            if (args.length >= 1 && args[0].equalsIgnoreCase("list")) {
                sender.sendMessage(ChatColor.GOLD + "Ranks: Owner, Admin, VIP, Guard, Member");
                return true;
            }
            if (args.length == 3 && args[0].equalsIgnoreCase("set")) {
                if (!sender.isOp()) {
                    sender.sendMessage(ChatColor.RED + "OP required.");
                    return true;
                }
                Player target = Bukkit.getPlayer(args[1]);
                if (target == null) {
                    sender.sendMessage(ChatColor.RED + "Player not online.");
                    return true;
                }
                playerRanks.put(target.getUniqueId(), args[2]);
                saveData();
                updateScoreboard(target);
                sender.sendMessage(ChatColor.GREEN + "Set rank of " + target.getName() + " to " + args[2]);
                return true;
            }
            sender.sendMessage(ChatColor.YELLOW + "Usage: /rank <set <player> <rank>|list>");
            return true;
        }

        if (!(sender instanceof Player player)) {
            sender.sendMessage("Players only.");
            return true;
        }

        if (cmd.equals("raid")) {
            String attackerClan = playerClans.get(player.getUniqueId());
            if (attackerClan == null) {
                player.sendMessage(ChatColor.RED + "Join or create a clan first.");
                return true;
            }
            if (args.length == 0) {
                player.sendMessage(ChatColor.YELLOW + "Usage: /raid <clanName|win|stop>");
                return true;
            }
            String arg = args[0].toLowerCase();
            if (arg.equals("win")) {
                String targetFound = null;
                for (Map.Entry<String, String> entry : activeRaids.entrySet()) {
                    if (entry.getValue().equalsIgnoreCase(attackerClan)) {
                        targetFound = entry.getKey();
                        break;
                    }
                }
                if (targetFound == null) {
                    player.sendMessage(ChatColor.RED + "Your clan has no active raid.");
                    return true;
                }
                transferTerritory(targetFound, attackerClan, player.getLocation());
                Bukkit.broadcastMessage(ChatColor.GOLD + "[RAID] Clan " + attackerClan.toUpperCase()
                        + " won the raid against " + targetFound.toUpperCase() + " and took this location!");
                sendDiscordMessage("RAID WON: Clan **" + attackerClan.toUpperCase() + "** took territory from **" + targetFound.toUpperCase() + "**!");
                return true;
            }

            if (arg.equals("stop")) {
                activeRaids.entrySet().removeIf(e -> e.getValue().equalsIgnoreCase(attackerClan));
                player.sendMessage(ChatColor.YELLOW + "Raid stopped.");
                return true;
            }

            String targetClan = arg;
            if (!clanMembers.containsKey(targetClan)) {
                player.sendMessage(ChatColor.RED + "Clan not found: " + targetClan);
                return true;
            }
            if (targetClan.equalsIgnoreCase(attackerClan)) {
                player.sendMessage(ChatColor.RED + "You cannot raid your own clan.");
                return true;
            }

            activeRaids.put(targetClan, attackerClan);
            castleRaidMode.put(targetClan, true);
            saveData();

            // Red title for 5 seconds (100 ticks)
            for (Player online : Bukkit.getOnlinePlayers()) {
                online.sendTitle(ChatColor.RED + "" + ChatColor.BOLD + "RAID",
                        ChatColor.YELLOW + attackerClan.toUpperCase() + " vs " + targetClan.toUpperCase(),
                        10, 100, 10);
            }
            Bukkit.broadcastMessage(ChatColor.RED + "[RAID] Clan " + attackerClan.toUpperCase()
                    + " started a RAID on " + targetClan.toUpperCase() + "!");
            sendDiscordMessage("RAID: Clan **" + targetClan.toUpperCase() + "** is being raided by **" + attackerClan.toUpperCase() + "**!");
            return true;
        }

        if (cmd.equals("clan")) {
            if (args.length == 0) {
                player.sendMessage(ChatCol
