<?xml version="1.0" encoding="UTF-8"?>
<xsl:stylesheet version="1.0" xmlns:xsl="http://www.w3.org/1999/XSL/Transform">
  <xsl:output method="xml" encoding="UTF-8"/>
  <xsl:template match="/records">
    <appleJournal><xsl:apply-templates select="record"/></appleJournal>
  </xsl:template>
  <xsl:template match="record">
    <entry>
      <xsl:if test="@destinationID"><xsl:attribute name="id"><xsl:value-of select="@destinationID"/></xsl:attribute></xsl:if>
      <xsl:copy-of select="@date | @syncID | @expectedRevision"/>
      <xsl:copy-of select="title"/>
      <message><xsl:value-of select="body"/></message>
      <xsl:if test="bookmark"><bookmarked><xsl:value-of select="bookmark"/></bookmarked></xsl:if>
      <xsl:if test="@platform = 'apple-journal'"><xsl:copy-of select="native"/></xsl:if>
    </entry>
  </xsl:template>
</xsl:stylesheet>
