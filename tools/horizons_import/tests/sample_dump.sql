-- A made-up sample in the shape of the Horizons phpMyAdmin export (tests only).
SET SQL_MODE = "NO_AUTO_VALUE_ON_ZERO";

CREATE TABLE `jlanguages` (`id` int(11) NOT NULL, `language` varchar(64) NOT NULL);
INSERT INTO `jlanguages` (`id`, `language`) VALUES
(1, 'لسان العربي المبين'),
(2, 'لسان الدعوة'),
(3, 'English');

CREATE TABLE `jplaces` (`id` int(11) NOT NULL, `makan` varchar(255) NOT NULL, `place` varchar(255) NOT NULL);
INSERT INTO `jplaces` (`id`, `makan`, `place`) VALUES
(20, 'المعزية القاهرة', 'Cairo, Egypt'),
(40, 'بدر', 'Badr'),
(50, 'بغداد', 'Baghdad'),
(134, 'دمشق', 'Damascus'),
(189, 'سورت', 'Surat'),
(214, 'كربلاء المعلى', 'Karbala , India'),
(266, 'بلا مكان', 'No Place'),
(274, 'ممبئي', 'Mumbai, India');

CREATE TABLE `jsources` (`id` int(11) NOT NULL, `ism` varchar(255), `name` varchar(255), `author` varchar(255), `iskitaab` tinyint(1));
INSERT INTO `jsources` (`id`, `ism`, `name`, `author`, `iskitaab`) VALUES
(1, 'لا علم لنا', 'Don\'t Know', '', 0),
(2, 'عيون الاخبار', 'Uyun al Akhbar', 'Syedna Idris Imaduddin RA', 1),
(5, 'مشاهدة', 'Eye Witness Account', '', 0),
(7, 'دفينة مفاخر آل النبي الطهر 1440', 'Risalah Ramadaniyah 1440', '', 1);

CREATE TABLE `jadwalmain` (`id` int(11) NOT NULL, `jdate` int(11), `jmonth` int(11), `jyear` int(11), `akhbar` text, `jplace` int(11), `jsource` int(11), `jaddedby` int(11), `language` int(11), `jcreated` datetime);
INSERT INTO `jadwalmain` (`id`, `jdate`, `jmonth`, `jyear`, `akhbar`, `jplace`, `jsource`, `jaddedby`, `language`, `jcreated`) VALUES
(1, 12, 3, -53, 'وكان ميلاد النبي صلع في عام الفيل  ( ع)', 266, 1, 11111111, 1, '2019-01-01 00:00:00'),
(2, 17, 3, -53, 'وكان ميلاد النبي صلع في عام الفيل  ( ع)', 266, 1, 11111111, 1, '2019-01-01 00:00:00'),
(3, 17, 3, -53, 'وكان ميلاد النبي صلع في عام الفيل  ( ع)', 266, 1, 11111111, 1, '2019-01-01 00:00:00'),
(4, 17, 9, 2, 'وقعة بدر الكبرى (ع، م)', 40, 1, 11111111, 1, '2019-01-01 00:00:00'),
(5, 0, 0, 145, 'ابتنى المنصور ابو جعفر مدينة بغداد (ع)', 266, 1, 11111111, 1, '2019-01-01 00:00:00'),
(6, 10, 1, 61, 'استشهاد الامام الحسين (في كربلاء ،م)', 266, 1, 11111111, 1, '2019-01-01 00:00:00'),
(7, 0, 6, 86, 'ومات عبد الملك بدمشق (ق) [xii]', 266, 1, 11111111, 1, '2019-01-01 00:00:00'),
(8, 0, 0, 1150, 'سنة قحط وقليل المطر (ر77)', 266, 1, 11111111, 1, '2019-01-01 00:00:00'),
(9, 5, 2, 1436, 'Huzurala TUS arrived in Mumbai', 274, 5, 11111111, 3, '2019-01-01 00:00:00'),
(10, 9, 4, 1437, 'Huzurala TUS arrived in Mumbai', 274, 5, 11111111, 3, '2019-01-01 00:00:00'),
(11, 3, 123, 1400, 'افتتاح مسجد في سورت (ع)', 266, 1, 11111111, 1, '2019-01-01 00:00:00'),
(12, 1, 1, 1963, 'مجلس في سورت', 189, 2, 11111111, 1, '2019-01-01 00:00:00'),
(13, 4, 5, 300, 'خبر لا مكان له (ف)', 266, 1, 11111111, 1, '2019-01-01 00:00:00'),
(14, 1, 7, 1100, 'شرف سيدنا بدر الدين برتبة الحدية', 266, 1, 11111111, 1, '2019-01-01 00:00:00'),
(16, 2, 9, 1438, 'عقد مجلس في سورت', 189, 7, 11111111, 1, '2019-01-01 00:00:00'),
(17, 2, 9, 1438, 'رأيت مجلسا في ممبئي', 274, 5, 11111111, 1, '2019-01-01 00:00:00'),
(18, 0, 6, 520, 'وفاة الداعي يحيى بن لمك رض', 266, 1, 11111111, 1, '2019-01-01 00:00:00'),
(19, 0, 0, 520, '(ع، م، ر44)', 266, 1, 11111111, 1, '2019-01-01 00:00:00'),
(15, 15, 9, 1394, 'It\'s a \"quoted\" line\\with a backslash (ع)', 20, 1, 11111111, 1, '2019-01-01 00:00:00');
