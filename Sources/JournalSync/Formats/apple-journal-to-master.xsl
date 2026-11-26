<?xml version="1.0" encoding="UTF-8"?>
<xsl:stylesheet version="1.0" xmlns:xsl="http://www.w3.org/1999/XSL/Transform">
  <xsl:output method="xml" encoding="UTF-8"/>
  <xsl:template match="/appleJournal">
    <records><xsl:apply-templates select="entry"/></records>
  </xsl:template>
  <xsl:template match="entry">
    <record platform="apple-journal">
      <xsl:copy-of select="@id | @date | @modified | title"/>
      <body><xsl:value-of select="message"/></body>
      <xsl:if test="bookmarked"><bookmark><xsl:value-of select="bookmarked"/></bookmark></xsl:if>
      <xsl:copy-of select="native"/>
    </record>
  </xsl:template>
</xsl:stylesheet>
