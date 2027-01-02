# Changelog privacy policy

Last changed: January 2, 2027

Changelog keeps your log on your iPhone. If you share it, your iPhone encrypts every entry before it leaves, and only the iPhones in that log can read it. I can't. Only if you say yes to crash and usage reports, they tell me when you saved an entry and what kind it was. The app has no ads, it doesn't follow you across other apps or websites, and I don't sell data. "I" means the developer, [@kivarsha](https://github.com/kivarsha) on GitHub.

## What stays on your iPhone

Your entries, your settings, and your baby's birth date and sex if you add them. Everything about your baby comes from you and the people you share with. The app can't store photos, and it uses the camera only to scan a code. If you never sign in, the app sends nothing to my server. Crash and usage reports are separate, and only go out if you say yes.

iPhone backups, to iCloud or a computer, include your log. A backup file you export yourself isn't encrypted, so anyone who has it can read it.

## What goes to the server

When you sign in with Apple, the server gets an ID from Apple, sign-in times and technical details such as your IP address. The app doesn't ask Apple for your name or email address.

When you create or join a shared log, two kinds of data go there.

Encrypted, so the server can't read them:

- Your entries, including notes. If you create a log, everything in your log goes in, except entries you've already deleted. That can include what other people entered in an earlier shared log. If you join one, the app asks about your older entries first. A running timer is sent once you stop it.
- The name you type in. A nickname is fine.
- Birth date and sex, if you've added them.
- A summary for the widgets on the other iPhones.

Not encrypted, because the server needs them to work:

- Which accounts are in a log, who created it and since when.
- When something was sent, by which account, and roughly how big it was. The server can't see whether it was a feed, a diaper or a note.
- An address that lets Apple wake the app on your iPhone. Those messages say that something is new, never what.

Entries can also be sent while the app is closed. "Copy diagnostics" in Settings copies a short text without entries, and you decide where to paste it.

The server is in the eastern United States and run by Supabase. [Supabase's terms](https://supabase.com/legal/dpa) let it use the data only on my instructions.

## Crash and usage reports, if you say yes

The app asks once whether it may send reports about itself. If you said yes in an earlier version, it asks again, because reports now say more. Until you say yes, it sends none and doesn't start the code that sends them. If you say no, everything else works the same. You can change your answer any time in Settings, under About: "Share reports".

If you say yes, I get these, usually within seconds:

- Crashes and hangs: what kind it was and where in the app's code it happened. That place can show what you were doing, for example if the app crashes in the bottle drawer.
- Problems the app notices: which step failed, such as saving an entry, syncing or reading the log's key, and the error code.
- Speed: how long the app takes to open, to show a drawer, to show an entry you just logged, to open Trends, to sync and to update the widgets, how smoothly it scrolls and how long it froze. I see how long each of these took, and which step took how long. Reports also say how much data a step handled, as a rounded size, never what was in it. They can also say which of the app's functions were running.
- Features: when you use Trends, Growth, the ring, the drawers, the + button, widgets, Siri, sharing, the next feed estimate or backups.
- What the app was doing, so that I can see what led to a problem: that you opened or left it and how long it was open, that you went to Today, Trends or Settings, opened or closed a drawer, or saved, changed or deleted an entry, and what kind it was, that it synced or did a step of sharing and how that ended, and what you allow it in iOS, such as using the camera.

Each report has the time it happened, the versions of the app and of iOS, and your iPhone model. Some also say whether Low Power Mode was on, how hot the iPhone was and roughly when you last opened the app. And each has a random ID that the app makes up for these reports. I use it to tell whether ten crashes happened on ten iPhones or on one. It isn't connected to your account or your log. My server knows when you sent something to a shared log, so someone with both could match the times and tell what kind of entry it was. I don't do that.

Reports show when you used the app, when you saved an entry and what kind it was, such as a bottle or a diaper. If you share your log, they also show when new entries arrived from the others. They never contain amounts, notes or names, your baby's birth date or sex, or anything on your screen.

The reports go to [Sentry](https://sentry.io/privacy/), a company that collects them for me, and are stored in the United States. To receive a report, Sentry's server sees your IP address, as any website does. I've set it not to store the address or a city worked out from it. Reports that can't be sent, for example without internet, wait on your iPhone until the app runs again. Sentry keeps speed, features and what the app was doing for 30 days, and everything else for 90 days at most.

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
| Your account and the shared logs you created | Settings, Account, Delete account | The log on your iPhone, unless you choose to erase it too. Entries you added to someone else's log stay there without your name. Your account's random ID stays on them. |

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
