# Play Store listing and checklist

## Listing

**App name** (30 max)

> UOMPer: student planner

**Short description** (80 max)

> Timetable, deadlines, grades and study groups for your whole semester.

**Full description** (4000 max)

> Your whole semester in one app: classes, deadlines, marks, notes, files and your class's group chat. Free, no ads, works offline.
>
> TIMETABLE
> • Day, week and month views, with a live line showing where you are
> • Import your timetable from a photo or PDF, or pick a ready-made one
> • Lecturer cancelled? Cross out that one class and its reminder goes too
> • Reminders before class, and a home screen widget with what's next
>
> DEADLINES
> • A board for homework, tests, projects and exams
> • Hold a card and drag it to In Progress or Done
> • Reminders you choose, from an hour to a week before
>
> GRADES
> • Add how a module is marked and fill in results as they come back
> • See what you need on the rest to pass, or for a C, B or A
> • CPA across every year, and a calculator for your target
>
> FOCUS
> • A focus timer with a daily goal, a streak and a weekly chart
>
> NOTES AND FILES
> • Notes with headings, checklists and colours that save as you type
> • A folder per module for your PDFs and photos, kept on your device
>
> STUDY GROUPS
> • Join your class with a code
> • One shared timetable, copied to yours in one tap
> • Shared exam dates, group chat with announcements, and a weekly focus ranking
> • Report or block anyone
>
> PHONE AND PC
> One account keeps your phone and the Windows app in sync. No internet? Keep working, it syncs later. You can also start as a guest, without an account.
>
> UOMPer is an independent student project. It is not affiliated with or endorsed by the University of Mauritius.

**Category:** Education. **Contact:** a support email address (shown publicly).
**Website:** https://uomper.pages.dev · **Privacy policy:** https://uomper.pages.dev/privacy
**Video:** upload `website/assets/videos/overview.mp4` to YouTube with ads off, then paste its link.

## Graphics

| Needed | Use |
|---|---|
| Icon, 512 x 512 | `website/assets/icon-512.png` |
| Feature graphic, 1024 x 500 | `docs/store/feature.png` |
| Phone screenshots, 2 to 8 | `docs/store/phone-*.png` |

## Data safety form

| Data | Collected | Shared | Why | Optional |
|---|---|---|---|---|
| Email address | Yes | No | Account | Yes (guest mode) |
| Name (display name) | Yes | No | Account, study groups | Yes |
| User ID | Yes | No | Account | No |
| Other in-app messages (group chat) | Yes | No | Study groups | Yes |
| Other user-generated content (classes, tasks, notes, marks) | Yes | No | Sync | No |
| Photos and files | Yes, only a timetable you choose to import | No (processed by Google for us, not kept) | Timetable import | Yes |

- Encrypted in transit: **yes**.
- People can ask for deletion: **yes**, in the app (Settings → Delete account) and at https://uomper.pages.dev/delete-account.
- No ads, no analytics, no location, no contacts.

Check these answers against the form's current wording before you submit it: they are your legal declaration.

## Other declarations

- **Exact alarms** (`USE_EXACT_ALARM`): the app is a timetable and calendar that reminds people right before a class or deadline.
- **User-generated content:** groups have reporting and blocking, and the terms say what isn't allowed. Reports arrive in
  the `reports` collection in Firestore: check it regularly.
- **AI:** Gemini only turns the person's own timetable into a list of classes. Nothing is published.
- **Target audience:** 18 and over is the simplest answer. Don't include under-13s.
- **Content rating:** answer yes to "users can interact".
- **App access:** reviewers can tap *Continue as guest*. Groups need an account, so give them a test login.

## Steps only the owner can do

1. Create the Play Console account (one-off fee, identity check).
2. New personal accounts must run a closed test before production. The current number of testers and days is in the console.
3. Upload `app-release.aab` and turn on Play App Signing. **Upload the existing release key** when asked, instead of letting
   Google make a new one. Otherwise phones that have the APK from the website can't update from the Play Store.
4. Firebase console → App Check: register the app for Play Integrity, add the Play signing key's SHA-256, watch the metrics
   for a few days, then enforce it for Firestore.
5. Google Cloud console → Credentials: restrict each API key to this app and to the APIs it uses.
