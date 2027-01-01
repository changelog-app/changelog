# Changelog privacy policy

Last changed: January 1, 2027

Changelog keeps your log on your iPhone. If you share it, your iPhone encrypts every entry before it leaves, and only the iPhones in that log can read it. I can't. The app has no ads, it doesn't follow you across other apps or websites, and I don't sell data. "I" means the developer, [@kivarsha](https://github.com/kivarsha) on GitHub.

## What stays on your iPhone

Your entries, your settings, and your baby's birth date and sex if you add them. Everything about your baby comes from you and the people you share with. The app can't store photos, and it uses the camera only to scan a code. If you never sign in, the app sends nothing to my server. Crash and usage reports are separate, and only go out if you say yes.

iPhone backups, to iCloud or a computer, include your log. A backup file you export yourself isn't encrypted, so anyone who has it can read it.

## What goes to the server

When you sign in with Apple, the server gets an ID from Apple, sign-in times and technical details such as your IP address. The app doesn't ask Apple for your name or email address.

When you create or join a shared log, two kinds of data go there.

Encrypted, so the server can't read them:

- Your entries, including notes. If you create a log, everything in your log goes in, except entries you've already deleted. That can include what other people entered in an earlier shared log. If you join one, the app asks about your older entries first. A running timer is sent once you stop it.
- The name you type in. A nickname is fine.
- Birth date and sex, if you say yes when the app asks or set them while you're sharing.
- A summary for the widgets on the other iPhones.

Not encrypted, because the server needs them to work:

- Which accounts are in a log, who created it and since when.
- When something was sent, by which account, and roughly how big it was. The server can't see whether it was a feed, a diaper or a note.
- An address that lets Apple wake the app on your iPhone. Those messages say that something is new, never what.

Entries can also be sent while the app is closed. "Copy diagnostics" in Settings copies a short text without entries, and you decide where to paste it.

The server is in the eastern United States and run by Supabase. [Supabase's terms](https://supabase.com/legal/dpa) let it use the data only on my instructions.

## Crash and usage reports, if you say yes

The app asks once whether it may send reports about itself. Until you say yes, it sends none and doesn't even start the code for it. If you say no, everything else works the same. You can change your answer any time in Settings, under About: "Share reports".

If you say yes, I get:

- Crashes and hangs: what kind it was and where in the app's code it happened.
- Speed: how long the app takes to open, to show a drawer, to show an entry you just logged and to open Trends, how smoothly it scrolls and how long it froze. For each of these, a few numbers a day.
- Features: which of these you used that day: Trends, Growth, the ring, the drawers, the + button, widgets, Siri, sharing, the next feed estimate, backups.

Each report also has the day, the versions of the app and of iOS, your iPhone model, and roughly how long your log is: under 500 entries, under 3,000, or more. And it has a random ID that the app makes up for these reports. I use it to tell whether ten crashes happened on ten iPhones or on one. It isn't connected to your account or your log.

Reports never contain your entries, notes or names, your baby's birth date or sex, or anything on your screen. They don't say what you logged or at what time, only things like "used the ring that day".

The reports go to [Sentry](https://sentry.io/privacy/), a company that collects them for me, and are stored in the United States. To receive a report, Sentry's server sees your IP address, as any website does. I've set it not to store the address. It does store when a report arrived. Sentry keeps the numbers about speed and features for 30 days and crash reports for 90 days at most.

If you turn it off, the app stops right away and deletes the random ID and any report that is still waiting on your iPhone. Sentry still has the earlier ones until their time is up. Erasing this iPhone in Settings does the same. Your yes isn't in iPhone backups, so a new iPhone asks again.

## Who can read a shared log

Everyone in the log can read all of it, including entries from before they joined. They can also find older versions of an entry, or a birth date that was changed or removed, if they know where to look.

The key that opens the log is on the iPhones in it. With iCloud Keychain on, Apple also keeps a copy for you that [Apple can't read](https://support.apple.com/en-us/102651). The QR code for inviting someone contains the key too, so don't photograph it or send it around. An invite works once, within ten minutes.

Someone who gets into your Apple Account and also has the key, from your iCloud Keychain or one of these codes, can open the log.

If every iPhone with the log and every backup is gone, the log can only come back if iCloud Keychain was on. Then you sign in on a new iPhone and the key is there. Otherwise nobody can bring it back. I can't either.

All this depends on the app doing what I say here. [Its code is public](https://github.com/changelog-app/changelog), so you or someone you trust can check.

## How to delete things

| To delete | Do this | What's left |
|---|---|---|
| One entry | Swipe it, or tap it and then Delete | The app hides it but doesn't wipe it. It stays in the log file on your phone, in backups and, if it was shared, on the other phones and encrypted on the server. So does the old version of an entry you edit. |
| Everything on this iPhone | Settings, Erase this iPhone | Your account, the shared log, other phones, older backups, and the log's key in your iCloud Keychain |
| The server's copy of a log you created | Settings, Caregivers, End sharing for everyone | The copy on each phone |
| Reports waiting on this iPhone, and their random ID | Settings, About, turn off Share reports | What Sentry already has, for 90 days at most |
| Your account and the shared logs you created | Settings, Account, Delete account | The log on your iPhone, unless you choose to erase it too. Entries you added to someone else's log stay there without your name. |

A shared log stays on the server until the person who created it ends sharing or deletes their account. Deleting the app does neither. The server has no backups. Its technical logs are kept for one day.

## When someone leaves a shared log

They get no new entries, and the server deletes their name. Their iPhone keeps the entries it has. The others keep the log, including what that person added. It's the same if the creator removes someone.

The log's key doesn't change when someone leaves. They can't get anything new from the server, but if you want a new key, end sharing and share again.

## Testing with TestFlight

Apple collects crash reports and usage details, such as your iPhone model, iOS version and how often you open the app, and shares them with me. You can't turn that off, whatever you answer about the app's own reports. I see your name and email address if I invited you by email, but not if you joined through a public link.

If you send feedback, Apple and I get your text, your screenshot and details about your iPhone. Check the screenshot first, because it may show your log. [Apple keeps feedback for one year](https://www.apple.com/legal/privacy/data/en/test-flight/). I use all this only to improve the app, and keep it for at most one year.

## Changes and questions

If this policy changes, I'll change the date at the top and say what's different in the TestFlight notes.

Questions? In the TestFlight app, open Changelog and tap Send Beta Feedback. Only Apple and I see what you write there.
